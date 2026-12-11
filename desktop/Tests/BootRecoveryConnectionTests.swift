import Foundation
import CryptoKit

private final class RecoveryClock {
    private let lock=NSLock();private var value:UInt64=0
    func read()->UInt64 {lock.lock();defer{lock.unlock()};return value}
    func set(_ time:UInt64){lock.lock();value=time;lock.unlock()}
}
private final class RecoveryBackend:BootRecoveryControlBackend {
    let model:ControlTestBackend
    var bootCommandsAvailable:Bool {true}
    var recoveryCommandsAvailable=true
    var onReserve:()->Void = {}
    var corrupt=0,fail=false,block=false
    let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
    private let lock=NSLock();private var count=0
    var reservations:Int {lock.lock();defer{lock.unlock()};return count}
    init(_ root:URL)throws{model=try ControlTestBackend(root:root)}
    func retainService(_ s:UInt32)throws{try model.retainService(s)}
    func releaseService(_ s:UInt32){model.releaseService(s)}
    func identity(_ s:UInt32)throws->BootServiceIdentity{try model.identity(s)}
    func open(_ s:UInt32)->BootOpenResult{model.open(s)}
    func close(_ c:UInt32)->Int32{model.close(c)}
    func call(_ c:UInt32,selector:UInt32,input:Data)->BootCallResult {
        if selector==0{return model.call(c,selector:0,input:input)}
        precondition(selector==7)
        lock.lock();count+=1;lock.unlock()
        let request=try! BootRecoveryReserveMessage.decode(input)
        precondition(request.query.request==1 && request.query.nonce==model.hello.nonce)
        precondition(request.prior.bytes.suffix(32)==Data(SHA256.hash(data:try! controlRecord(model.root))))
        var reply=input;reply[10]=9;reply[12]=248;reply.append(Data(repeating:8,count:16))
        for i in 0..<8{reply.append(UInt8(truncatingIfNeeded:UInt64(2_000_000)>>(8*i)))}
        onReserve();if block{entered.signal();allow.wait()}
        if corrupt==1{reply[56]^=1};if corrupt==2{reply[223]^=1};if corrupt==3{reply.removeLast()}
        return BootCallResult(status:fail ? -7:0,bytes:reply,actual:reply.count)
    }
}
@main struct BootRecoveryConnectionTests {
    static var checks=0
    static let policy=BootControlPolicy(enabled:true,pins:BootDriverPins(hashes:[Data(repeating:1,count:20)]))
    static func check(_ v:Bool,_ label:String){checks+=1;precondition(v,label)}
    static func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static func root()throws->URL {
        let r=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-connection-\(UUID())")
        try FileManager.default.createDirectory(at:r,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return r
    }
    static func makeDirty(_ r:URL)throws {
        let s=try BootSessionStore(directory:r)
        _ = try s.prepare(binding:BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:UUID()),connectionNonce:Data(repeating:41,count:16))
    }
    static func main() throws {
        check(!BootSessionStore.recoveryTransactionsAvailable,"journal recovery still disabled in this production-mode test build")
        let real=IOKitBootRecoveryControlBackend()
        check(!real.bootCommandsAvailable && !real.recoveryCommandsAvailable,"independent production gates")
        for selector:UInt32 in [2,3,4,5,6,7,8,9]{check(real.call(0,selector:selector,input:Data()).status != 0,"no production command forwarding")}
        rejects("production connection disabled"){_ = try BootControlConnection(service:1,backend:real)}
        for mode in 0..<9 {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try makeDirty(r);let original=try controlRecord(r),store=try BootSessionStore(directory:r),backend=try RecoveryBackend(r),clock=RecoveryClock()
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy,now:{clock.read()})
            defer{connection.close()}
            if mode==1{backend.corrupt=1};if mode==2{backend.corrupt=2};if mode==3{backend.corrupt=3};if mode==4{backend.fail=true}
            if mode==5{backend.onReserve={clock.set(2_000_000_000)}}
            if mode==6{backend.model.changedAt=6}
            if mode==7{backend.recoveryCommandsAvailable=false}
            if mode==8{backend.onReserve={try! Data("corrupted externally".utf8).write(to:r.appendingPathComponent("boot-session.json"))}}
            if mode==0 {
                try connection.reserveRecovery(store:store)
                check(connection.phase == .recoveryReserved && connection.remoteRecoveryReservationAttempted,"reserved phase without boot")
                rejects("production journal activation gate"){try connection.activateRecovery()}
                check(!connection.recoveryJournalWriteStarted && !connection.remoteRecoveryActivationAttempted,"disabled activation has no durable or native effect")
                check(try connection.recoveryRemainingNanoseconds()==2_000_000_000,"send-based budget retained")
                rejects("duplicate reserve"){try connection.reserveRecovery(store:store)}
                rejects("regular prepare cannot bypass held reservation"){try connection.begin(store:store)}
                clock.set(2_000_000_000)
                rejects("budget expires without reuse"){_ = try connection.recoveryRemainingNanoseconds()}
                check(connection.phase == .recoveryUncertain,"expired native reservation remains uncertain")
            }else{
                rejects("bad/late reservation reply \(mode)"){try connection.reserveRecovery(store:store)}
                if mode==7{check(backend.reservations==0 && !connection.remoteRecoveryReservationAttempted,"capability denial before submit")}
                else{check(connection.phase == .recoveryUncertain && backend.reservations==1,"uncertain delivery never retried")}
            }
            if mode != 8 {check(try controlRecord(r)==original,"reservation never writes the journal")}
            connection.close();connection.close();check(backend.model.closeCount==1 && backend.model.releaseCount==1,"native rights consumed exactly once")
        }
        do {
            let a=try root(),b=try root();defer{try? FileManager.default.removeItem(at:a);try? FileManager.default.removeItem(at:b)}
            try makeDirty(a);let data=try controlRecord(a)
            try data.write(to:b.appendingPathComponent("boot-session.json"));try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:b.appendingPathComponent("boot-session.json").path)
            let first=try BootSessionStore(directory:a),second=try BootSessionStore(directory:b),claim=try first.recoveryClaim()
            try first.validateRecoveryClaim(claim)
            rejects("claim cannot be transferred to cloned store"){try second.validateRecoveryClaim(claim)}
            check(claim.priorBytes.count==88,"claim exact internal format")
        }
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try makeDirty(r);var store:BootSessionStore?=try BootSessionStore(directory:r)
            weak let observedStore=store
            let backend=try RecoveryBackend(r),clock=RecoveryClock()
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy,now:{clock.read()})
            try connection.reserveRecovery(store:store!);store=nil
            check(observedStore != nil,"successful reservation retains the caller's store")
            rejects("held reservation preserves file lock"){_ = try BootSessionStore(directory:r)}
            backend.model.blockClose=true;let done=DispatchSemaphore(value:0)
            DispatchQueue.global().async{connection.close();done.signal()}
            check(backend.model.closeEntered.wait(timeout:.now()+5) == .success,"successful reservation close blocked")
            check(observedStore != nil,"store retained through SDK close")
            backend.model.allowClose.signal();check(done.wait(timeout:.now()+5) == .success,"close actually retired")
            check(observedStore == nil,"store released after native close returns")
        }
        for active in [false,true] {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            let store=try BootSessionStore(directory:r),backend=try RecoveryBackend(r)
            if active{_ = try store.prepare(binding:BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:UUID()))}
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy)
            rejects("empty/active record rejected before native reservation"){try connection.reserveRecovery(store:store)}
            check(backend.reservations==0 && !connection.remoteRecoveryReservationAttempted,"no submit without eligible source")
        }
        // A late reply and blocked close must retain the store lock until close returns.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try makeDirty(r);var store:BootSessionStore?=try BootSessionStore(directory:r)
            let backend=try RecoveryBackend(r),lifetime=BootControlLifetime();backend.block=true;backend.model.blockClose=true;backend.model.closeStatus = -8
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy,lifetime:lifetime),done=DispatchSemaphore(value:0)
            DispatchQueue.global().async{[held=store!] in do{try connection.reserveRecovery(store:held);fatalError("late success")}catch{};done.signal()}
            check(backend.entered.wait(timeout:.now()+5) == .success,"reserve RPC blocked")
            store=nil;lifetime.stop()
            rejects("store retained while RPC pending"){_ = try BootSessionStore(directory:r)}
            backend.allow.signal()
            check(backend.model.closeEntered.wait(timeout:.now()+5) == .success,"late reply proceeds only to close")
            rejects("store retained while close pending"){_ = try BootSessionStore(directory:r)}
            backend.model.allowClose.signal()
            check(done.wait(timeout:.now()+5) == .success,"worker actually returns")
            check(connection.phase == .recoveryUncertain && connection.closeError == -8,"late reply and close error preserved")
            let reopened=try BootSessionStore(directory:r);check(try reopened.snapshot().phase == .dirty,"journal still DIRTY after retirement")
            connection.close();check(backend.model.closeCount==1,"close error does not double-consume right")
        }
        print("Recovery connection: \(checks) checks; pinned session, exact store claim/receipt, no retry, deadline, late reply and blocked-close retention; simulated IOKit only")
    }
}
