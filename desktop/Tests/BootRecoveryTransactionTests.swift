import Foundation
import CryptoKit
import Darwin

@main struct BootRecoveryTransactionTests {
    static var checks=0
    static func check(_ value:Bool,_ label:String){checks+=1;precondition(value,label)}
    static func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static func temporary() throws ->URL {
        let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-transaction-\(UUID())")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return root
    }
    static func binding(_ id:UInt64)->BootDeviceBinding {BootDeviceBinding(registryID:id,transportEpoch:1,serviceInstance:UUID())}
    static let nonce=Data(repeating:42,count:16)
    static func record(_ root:URL) throws ->Data {try Data(contentsOf:root.appendingPathComponent("boot-session.json"))}
    static func dirty(_ root:URL) throws ->PersistentBootLease {
        let store=try BootSessionStore(directory:root)
        return try store.prepare(binding:binding(11),connectionNonce:Data(repeating:41,count:16))
    }
    static func boundary(_ lease:PersistentBootLease)->BootBoundaryReport {
        BootBoundaryReport(lease:lease,awaitingCommit:true,coldVerified:true,firmwareFrames:212,bbWrites:174,firmwareControl:0xc000022,bbControl:0x300007,windowsRestored:true,quietMicroseconds:250000,quietAgeAtDrainAcceptanceMicroseconds:0,discardedBuffers:0,pending:0,cancellations:0,controlPending:false,h2cSubmissions:0)
    }
    static func payload(_ bytes:Data)throws->[String:Any] {
        let envelope=try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
        return try JSONSerialization.jsonObject(with:Data(base64Encoded:envelope["payload"] as! String)!) as! [String:Any]
    }
    static func install(_ fields:[String:Any],at root:URL) throws {
        let bytes=try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys])
        let envelope:[String:Any] = ["payload":bytes.base64EncodedString(),"sha256":SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()]
        try JSONSerialization.data(withJSONObject:envelope,options:[.sortedKeys]).write(to:root.appendingPathComponent("boot-session.json"))
    }
    static func main() throws {
        if CommandLine.arguments.count==4 && CommandLine.arguments[1]=="--crash" {
            let root=URL(fileURLWithPath:CommandLine.arguments[2]),point=CommandLine.arguments[3]
            let store=try BootSessionStore(directory:root,checkpoint:{if $0==point{_exit(77)}})
            let auth=try store._testAuthorizeRecovery(binding:binding(22),nonce:nonce)
            _ = try store.recover(auth);_exit(78)
        }
        check(BootSessionStore.recoveryTransactionsAvailable,"explicit test build")
        do {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            let old=try dirty(root)
            var oldFields=try payload(record(root)),ledger=Data(base64Encoded:oldFields["ledger"] as! String)!
            ledger[10]=1;ledger[200]=1;oldFields["ledger"]=ledger.base64EncodedString();try install(oldFields,at:root)
            let before=try record(root),store=try BootSessionStore(directory:root)
            check(try store.snapshot().reserved==4,"old context contains consumed sequences")
            let target=binding(22),auth=try store._testAuthorizeRecovery(binding:target,nonce:nonce)
            let next=try store.recover(auth),snapshot=try store.snapshot(),bytes=try record(root)
            check(next.id != old.id && next.generation==old.generation+1 && next.binding==target,"fresh lease/binding/generation")
            check(snapshot.phase == .dirty && snapshot.hasActiveLease,"recovery prepares DIRTY, never CLEAN")
            check(snapshot.reserved==2 && snapshot.available==254,"new context starts with boot-only reservations")
            let names=try FileManager.default.contentsOfDirectory(atPath:root.path).filter{$0.hasPrefix("archive-")}
            check(names.count==1,"single original archive")
            check(try recordAt(root,names[0])==before,"exact old bytes archived")
            let fields=try payload(bytes)
            check(fields["previousSHA256"] as? String==SHA256.hash(data:before).map{String(format:"%02x",$0)}.joined(),"new record chains old hash")
            rejects("old lease cannot commit"){_ = try store.commit(boundary(old))}
            rejects("authorization cannot replay"){_ = try store.recover(auth)}
            let admission=try store.admission(for:next,connectionNonce:nonce)
            check(admission.lease==next && admission.connectionNonce==nonce,"admission minted only for new durable DIRTY")
            _ = try store.commit(boundary(next));check(try store.snapshot().phase == .cleanRecorded,"normal boundary required for CLEAN")
        }
        // Bind the capability to the exact store object, not merely cloned bytes.
        do {
            let a=try temporary(),b=try temporary();defer{try? FileManager.default.removeItem(at:a);try? FileManager.default.removeItem(at:b)}
            _ = try dirty(a);let original=try record(a)
            try original.write(to:b.appendingPathComponent("boot-session.json"));try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:b.appendingPathComponent("boot-session.json").path)
            let first=try BootSessionStore(directory:a),second=try BootSessionStore(directory:b)
            let auth=try first._testAuthorizeRecovery(binding:binding(22),nonce:nonce)
            rejects("cloned record is not the authorized store"){_ = try second.recover(auth)}
            _ = try first.recover(auth);check(try record(b)==original,"foreign store unchanged")
        }
        for mode in 0..<10 {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            let old=try dirty(root),before=try record(root),store=try BootSessionStore(directory:root)
            var target=binding(22),newNonce=nonce,time:UInt64=10
            if mode==0{target=BootDeviceBinding(registryID:11,transportEpoch:2,serviceInstance:UUID())}
            if mode==1{target=BootDeviceBinding(registryID:22,transportEpoch:2,serviceInstance:old.binding.serviceInstance)}
            if mode==2{newNonce=Data(repeating:41,count:16)}
            if mode==3{newNonce=Data(repeating:0,count:16)}
            if mode==4{newNonce=Data([1])}
            if mode==5{target=BootDeviceBinding(registryID:0,transportEpoch:2,serviceInstance:UUID())}
            if mode==8{target=BootDeviceBinding(registryID:22,transportEpoch:2,serviceInstance:UUID(uuid:(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)))}
            if mode==9{target=BootDeviceBinding(registryID:22,transportEpoch:0,serviceInstance:UUID())}
            let auth=try store._testAuthorizeRecovery(binding:target,nonce:newNonce,lifetime:10,now:{time})
            if mode==6{time=20};if mode==7{time=9}
            rejects("invalid authorization \(mode)"){_ = try store.recover(auth)}
            check(try record(root)==before,"preflight rejection preserves original")
        }
        do {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            let store=try BootSessionStore(directory:root)
            rejects("empty store cannot mint even a test authorization"){_ = try store._testAuthorizeRecovery(binding:binding(22),nonce:nonce)}
            let lease=try store.prepare(binding:binding(11))
            let activeAuth=try store._testAuthorizeRecovery(binding:binding(22),nonce:nonce)
            rejects("active lease cannot be replaced"){_ = try store.recover(activeAuth)}
            _ = try store.commit(boundary(lease));let before=try record(root)
            let cleanAuth=try store._testAuthorizeRecovery(binding:binding(22),nonce:nonce)
            rejects("CLEAN is not a DIRTY recovery source"){_ = try store.recover(cleanAuth)}
            check(try record(root)==before,"CLEAN preflight rejection does not write")
        }
        for generation in [UInt64.max,UInt64.max-1] {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            _ = try dirty(root);var fields=try payload(record(root));fields["generation"]=NSNumber(value:generation);try install(fields,at:root)
            let before=try record(root),store=try BootSessionStore(directory:root)
            let auth=try store._testAuthorizeRecovery(binding:binding(22),nonce:nonce)
            rejects("generation overflow"){_ = try store.recover(auth)}
            check(try record(root)==before,"exhausted generation does not write")
        }
        enum Injected:Error {case failure}
        let points=["archive.beforeCreate","archive.afterWrite","archive.afterFullSync","archive.afterDirectorySync","state.beforeCreate","state.afterWrite","state.afterFullSync","state.beforeRename","state.afterRename","state.afterDirectorySync","state.afterMetadataFlush"]
        for point in points {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            _ = try dirty(root)
            var store:BootSessionStore?=try BootSessionStore(directory:root,checkpoint:{if $0==point{throw Injected.failure}})
            let auth=try store!._testAuthorizeRecovery(binding:binding(22),nonce:nonce)
            rejects("interruption \(point)"){_ = try store!.recover(auth)}
            rejects("poisoned recovery instance"){_ = try store!.snapshot()};store=nil
            let reopened=try BootSessionStore(directory:root)
            check(try reopened.snapshot().phase == .dirty && !reopened.snapshot().hasActiveLease,"interruption leaves old or new DIRTY without adoption")
            rejects("no automatic prepare after restart"){_ = try reopened.prepare(binding:binding(33))}
        }
        do {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            _ = try dirty(root);var time:UInt64=0
            var store:BootSessionStore?=try BootSessionStore(directory:root,checkpoint:{if $0=="state.afterMetadataFlush"{time=10}})
            let auth=try store!._testAuthorizeRecovery(binding:binding(22),nonce:nonce,lifetime:10,now:{time})
            rejects("authorization expires during durable write"){_ = try store!.recover(auth)}
            rejects("late write does not grant active lease"){_ = try store!.snapshot()};store=nil
            let reopened=try BootSessionStore(directory:root)
            check(try reopened.snapshot().generation==2 && !reopened.snapshot().hasActiveLease,"late write remains new DIRTY after reopen")
        }
        for point in ["archive.afterFullSync","state.afterRename","state.afterMetadataFlush"] {
            let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
            _ = try dirty(root)
            let child=Process();child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);child.arguments=["--crash",root.path,point]
            try child.run();child.waitUntilExit();check(child.terminationStatus==77,"process death at recovery checkpoint")
            let reopened=try BootSessionStore(directory:root)
            check(try reopened.snapshot().phase == .dirty && !reopened.snapshot().hasActiveLease,"process death never adopts recovery")
        }
        print("Boot recovery transaction: \(checks) checks; simulated authorization, real durable archive/new DIRTY, interrupted writes/process death, no lease reuse")
    }
    static func recordAt(_ root:URL,_ name:String)throws->Data {try Data(contentsOf:root.appendingPathComponent(name))}
}
