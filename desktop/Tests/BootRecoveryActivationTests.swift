import Foundation

@main struct BootRecoveryActivationTests {
    static var checks=0
    static let policy=BootControlPolicy(enabled:true,pins:BootDriverPins(hashes:[Data(repeating:1,count:20)]))
    static func check(_ v:Bool,_ label:String){checks+=1;precondition(v,label)}
    static func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static func root()throws->URL {
        let r=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-activation-\(UUID())")
        try FileManager.default.createDirectory(at:r,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return r
    }
    static func dirty(_ r:URL)throws {
        let s=try BootSessionStore(directory:r);_ = try s.prepare(binding:BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:UUID()),connectionNonce:Data(repeating:41,count:16))
    }
    static func main() throws {
        check(BootSessionStore.recoveryTransactionsAvailable,"test-only journal activation enabled")
        for mode in 0..<9 {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let original=try controlRecord(r),clock=ActivationClock(),backend=try ActivationBackend(r),lifetime=BootControlLifetime()
            var armed=false
            let store=try BootSessionStore(directory:r,checkpoint:{point in
                if armed && point=="state.afterMetadataFlush" {
                    if mode==2{clock.set(2_000_000_000)}
                    if mode==3{throw BootStoreError.system("injected durable write failure",5)}
                    if mode==8{lifetime.stop()}
                }
            })
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy,lifetime:lifetime,now:{clock.read()})
            defer{connection.close()};try connection.reserveRecovery(store:store);armed=true
            if mode==1{clock.set(2_000_000_000)}
            if mode==4{backend.failAt=8};if mode==5{backend.corruptAt=8}
            if mode==6{backend.onEffect={if $0==8{lifetime.stop()}}}
            if mode==7{backend.model.changedAt=8}
            if mode==0 {
                try connection.activateRecovery()
                check(connection.phase == .prepared && connection.durableRecoveryDirtyWritten && connection.remoteRecoveryActivationAttempted,"new durable DIRTY precedes activation")
                check(backend.selectors==[0,7,8],"one reserve and one activation on same counter sequence")
                rejects("duplicate activation"){try connection.activateRecovery()}
                check(try connection.pollBoundary(),"normal boundary after activation")
                _ = try connection.commit(store:store)
                check(connection.phase == .complete && connection.durableCleanWritten,"CLEAN only after normal boot boundary and commit")
                check(backend.selectors==[0,7,8,3,4],"no retry or separate connection")
            }else {
                rejects("recovery fault \(mode)"){try connection.activateRecovery()}
                check(connection.phase == .recoveryUncertain,"uncertainty preserved")
                rejects("uncertain activation cannot replay"){try connection.activateRecovery()}
                if [1,2,3,7,8].contains(mode){check(!connection.remoteRecoveryActivationAttempted && !backend.selectors.contains(8),"no activation after failed permit/write/deadline")}
                else{check(backend.selectors.filter{$0==8}.count==1,"uncertain activation delivered at most once")}
                if mode==1 || mode==7{check(try controlRecord(r)==original && !connection.recoveryJournalWriteStarted,"permit failure leaves old record")}
                if mode==2 || mode==3{check(connection.recoveryJournalWriteStarted && !connection.durableRecoveryDirtyWritten,"late/failed fsync is not acknowledged as usable DIRTY");rejects("poisoned store not adopted"){_ = try store.snapshot()}}
                if [4,5,6,8].contains(mode){check(connection.durableRecoveryDirtyWritten && controlPhase(r)=="DIRTY","known new DIRTY remains fenced")}
            }
            connection.close();connection.close();check(backend.model.closeCount==1,"close right consumed once")
        }
        // Full host connection + actual fsync + the independent C++ endpoint model.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=ActivationClock();backend.pipe=true
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy,now:{clock.read()});defer{connection.close()}
            try connection.reserveRecovery(store:store);try connection.activateRecovery();check(try connection.pollBoundary(),"C++ full boot boundary")
            _ = try connection.commit(store:store)
            check(connection.phase == .complete && backend.selectors==[0,7,8,3,4],"C++ native reservation/full boot/commit via host connection")
            check(try store.snapshot().phase == .cleanRecorded,"durable journal integration")
        }
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=ActivationClock()
            let connection=try BootControlConnection(service:1,backend:backend,policy:policy,now:{clock.read()});defer{connection.close()}
            try connection.reserveRecovery(store:store);try connection.activateRecovery();_ = try connection.pollBoundary();backend.failAt=4
            rejects("lost final commit ACK"){_ = try connection.commit(store:store)}
            check(connection.phase == .commitUncertain && connection.durableCleanWritten,"CLEAN uncertainty outranks recovery uncertainty")
            check(try store.snapshot().phase == .cleanRecorded,"no rollback of durable CLEAN")
        }
        print("Recovery activation: \(checks) checks; sealed live permit, real durable recovery, one activation, deadlines/failures and C++ full-flow integration; simulated USB only")
    }
}
