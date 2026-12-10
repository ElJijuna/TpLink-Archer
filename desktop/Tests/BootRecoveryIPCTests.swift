import Foundation
import CryptoKit

@main struct BootRecoveryIPCTests {
    static var checks=0
    static func check(_ v:Bool,_ label:String){checks+=1;precondition(v,label)}
    static func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static func file(_ name:String)throws->Data {try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/recovery-\(name)-stage211.bin"))}
    static func read(_ handle:FileHandle,_ count:Int)throws->Data {
        var bytes=Data();while bytes.count<count {let part=handle.readData(ofLength:count-bytes.count);guard !part.isEmpty else{throw BootIPCError.malformed};bytes.append(part)};return bytes
    }
    static func main() throws {
        let reserve=try file("reserve"),receipt=try file("receipt"),activate=try file("activate")
        let r=try BootRecoveryReserveMessage.decode(reserve),p=try BootRecoveryReceiptMessage.decode(receipt),a=try BootRecoveryActivateMessage.decode(activate)
        check(try r.encoded()==reserve,"reserve independent fixture roundtrip")
        check(try a.encoded()==activate,"activate independent fixture roundtrip")
        check(p.ticket==a.ticket && p.grantMicroseconds==2_000_000,"independent receipt")
        for n in 0..<224{rejects("reserve truncation"){_ = try BootRecoveryReserveMessage.decode(Data(reserve.prefix(n)))}}
        for n in 0..<248{rejects("receipt truncation"){_ = try BootRecoveryReceiptMessage.decode(Data(receipt.prefix(n)))}}
        for n in 0..<152{rejects("activate truncation"){_ = try BootRecoveryActivateMessage.decode(Data(activate.prefix(n)))}}
        for data in [reserve,receipt,activate]{rejects("not a 136-byte command"){_ = try BootIPCFrame.decode(data)}}
        for at in [0,8,10,12,72,88,96,104]{var bad=reserve;bad[at]^=0xff;rejects("malformed reserve field"){_ = try BootRecoveryReserveMessage.decode(bad)}}
        var bad=receipt;bad[240]^=1;rejects("fixed grant budget"){_ = try BootRecoveryReceiptMessage.decode(bad)}
        bad=receipt;for i in 224..<240{bad[i]=0};rejects("zero ticket"){_ = try BootRecoveryReceiptMessage.decode(bad)}
        for at in [56,136,223]{bad=receipt;bad[at]^=1;rejects("receipt must echo exact request"){_ = try BootRecoveryBudget(receiptData:bad,requestData:reserve,sentAt:0,receivedAt:1)}}
        let budget=try BootRecoveryBudget(receiptData:receipt,requestData:reserve,sentAt:100,receivedAt:200)
        check(try budget.remainingNanoseconds(now:200)==1_999_999_900,"entire roundtrip deducted from send-based deadline")
        rejects("exact deadline expired"){_ = try budget.remainingNanoseconds(now:2_000_000_100)}
        rejects("expired budget cannot revive"){_ = try budget.remainingNanoseconds(now:300)}
        let regressed=try BootRecoveryBudget(receiptData:receipt,requestData:reserve,sentAt:100,receivedAt:200)
        rejects("clock regression"){_ = try regressed.remainingNanoseconds(now:199)}
        rejects("clock recovery cannot revive budget"){_ = try regressed.remainingNanoseconds(now:201)}
        for times:(UInt64,UInt64) in [(100,99),(0,2_000_000_000),(UInt64.max-1,UInt64.max)] {
            rejects("invalid/late/overflow receipt time"){_ = try BootRecoveryBudget(receiptData:receipt,requestData:reserve,sentAt:times.0,receivedAt:times.1)}
        }
        let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-wire-\(UUID())")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? FileManager.default.removeItem(at:root)}
        let previousBinding=BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:UUID())
        var oldStore:BootSessionStore?=try BootSessionStore(directory:root)
        let oldLease=try oldStore!.prepare(binding:previousBinding,connectionNonce:Data(repeating:41,count:16))
        let oldBytes=try Data(contentsOf:root.appendingPathComponent("boot-session.json"));oldStore=nil
        let store=try BootSessionStore(directory:root)
        let allHello=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-ipc-stage201.bin"))
        let hello=try BootIPCFrame.decode(Data(allHello.prefix(136)))
        var prior=Data()
        func put(_ value:UInt64){for i in 0..<8{prior.append(UInt8(truncatingIfNeeded:value>>(8*i)))}}
        put(oldLease.binding.registryID);put(oldLease.binding.transportEpoch)
        var instance=oldLease.binding.serviceInstance.uuid,id=oldLease.id.uuid
        prior.append(withUnsafeBytes(of:&instance){Data($0)});prior.append(withUnsafeBytes(of:&id){Data($0)})
        put(oldLease.generation);prior.append(contentsOf:SHA256.hash(data:oldBytes))
        var query=hello;query.kind = .status;query.request=1
        let request=try BootRecoveryReserveMessage(query:query,prior:BootRecoveryPriorMessage(prior)).encoded()
        let child=Process(),input=Pipe(),output=Pipe();child.executableURL=URL(fileURLWithPath:"build/driverkit/driver-boot-recovery-ipc-test");child.arguments=["--pipe"]
        child.standardInput=input;child.standardOutput=output;try child.run();defer{if child.isRunning{child.terminate()}}
        try input.fileHandleForWriting.write(contentsOf:request)
        let proof=try read(output.fileHandleForReading,248),liveBudget=try BootRecoveryBudget(receiptData:proof,requestData:request,sentAt:0,receivedAt:1000)
        check(try liveBudget.remainingNanoseconds(now:1001)>0,"C++ receipt valid within modeled host budget")
        let auth=try store._testAuthorizeRecovery(binding:hello.deviceBinding(),nonce:hello.nonce,now:{1000})
        let lease=try store.recover(auth),admission=try store.admission(for:lease,connectionNonce:hello.nonce)
        let prepared=try BootPreparedRequest(admission:admission,hello:hello,request:2)
        let activation=try BootRecoveryActivateMessage(prepare:BootIPCFrame.decode(prepared.bytes),ticket:liveBudget.receipt.ticket).encoded()
        try input.fileHandleForWriting.write(contentsOf:activation)
        check(try read(output.fileHandleForReading,152)==activation,"native model consumes reservation and echoes exact activation")
        query.request=3;try input.fileHandleForWriting.write(contentsOf:query.encoded())
        let boundary=try BootBoundaryMessage.decode(read(output.fileHandleForReading,192))
        let committed=try store.commit(boundary.report(admission:admission,hello:hello,request:3))
        let commit=try BootCommitRequest(receipt:committed,hello:hello,request:4)
        try input.fileHandleForWriting.write(contentsOf:commit.bytes)
        check(try read(output.fileHandleForReading,136)==commit.bytes,"native model accepts durable CLEAN commit")
        child.waitUntilExit();check(child.terminationStatus==0,"C++ harness exits after complete simulated boot")
        check(try store.snapshot().phase == .cleanRecorded,"real fsync journal reaches CLEAN through normal boundary only")
        print("Recovery IPC Swift: \(checks) checks; three wire fixtures, send-based deadline, real fsync recovery → C++ reservation/full simulated boot → durable commit; no real USB")
    }
}
