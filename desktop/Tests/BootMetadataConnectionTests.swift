import Foundation
import CryptoKit

final class FakeBootBackend:BootMetadataBackend {
    var retained=0,released=0,opens=0,closes=0,calls:[UInt32]=[],snapshots=0
    var openStatus:Int32=0,openHandle:UInt32=2,callStatus:Int32=0,closeStatus:Int32=0
    var counters:[UInt64]=[]
    var outputSize=136,mutateReply=false,shortReply=false,badHello=false,changedAt=0,failSnapshotAt=0,failRetain=false
    var identityValue=BootServiceIdentity(serviceRegistryID:200,interfaceRegistryID:100,userClass:"ArcherUSB",serverName:"local.archer.control.driver",codeHash:Data(repeating:1,count:20),networkService:true,usbInterface:true)
    var hello=BootIPCFrame()
    init(){hello.registry=100;hello.epoch=9;hello.instance=Data(1...16);hello.nonce=Data(17...32)}
    func retainService(_ service:UInt32)throws {if failRetain{throw BootConnectionError.closed};retained+=1}
    func releaseService(_ service:UInt32){released+=1}
    func identity(_ service:UInt32)throws->BootServiceIdentity {
        snapshots+=1;if snapshots==failSnapshotAt{throw BootConnectionError.identity}
        if snapshots==changedAt{return BootServiceIdentity(serviceRegistryID:201,interfaceRegistryID:100,userClass:"ArcherUSB",serverName:"local.archer.control.driver",codeHash:Data(repeating:1,count:20),networkService:true,usbInterface:true)}
        return identityValue
    }
    func open(_ service:UInt32)->BootOpenResult {opens+=1;return BootOpenResult(status:openStatus,connection:openHandle)}
    func close(_ connection:UInt32)->Int32 {closes+=1;return closeStatus}
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
        calls.append(selector);var bytes=(try? hello.encoded()) ?? Data()
        if selector==0 && badHello {var other=hello;other.registry+=1;bytes=try! other.encoded()}
        if selector==1 {if let f=try? BootIPCFrame.decode(input){counters.append(f.request)};bytes=input;if mutateReply{bytes[56]^=1}}
        if shortReply{bytes.removeLast()}
        return BootCallResult(status:callStatus,bytes:bytes,actual:outputSize)
    }
}
@main struct BootMetadataConnectionTests {
    static var checks=0
    static let pins=BootDriverPins(hashes:[Data(repeating:1,count:20)])
    static func check(_ value:@autoclosure()->Bool,_ text:String){checks+=1;if !value(){fatalError(text)}}
    static func rejects(_ text:String,_ action:()throws->Void){do{try action();fatalError("accepted "+text)}catch{checks+=1}}
    static func temporary()throws->URL {let url=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-channel-test-\(UUID())");try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return url}
    static func main()throws {
        let denied=FakeBootBackend();rejects("unconfigured default"){_ = try BootMetadataConnection(service:1,backend:denied)}
        check(denied.retained==0&&denied.opens==0&&denied.calls.isEmpty,"no IOKit activity before pins")
        let real=IOKitBootMetadataBackend();check(real.call(0,selector:2,input:Data()).status != 0,"production adapter cannot forward boot selector")
        check(real.call(0,selector:0,input:Data()).status != 0,"null connection rejected without OS call")
        check(!BootDriverPins(hashes:[Data(repeating:0,count:20)]).configured,"placeholder pins invalid")
        check(!BootDriverPins(hashes:[Data(repeating:1,count:32)]).configured,"firmware SHA is not CDHash")
        check(try! BootDriverPins.decodeHash(String(repeating:"aF",count:20))==Data(repeating:0xaf,count:20),"strict mixed-case CDHash")
        rejects("hash whitespace"){_ = try BootDriverPins.decodeHash(" "+String(repeating:"aa",count:20))}
        rejects("hash nonhex"){_ = try BootDriverPins.decodeHash(String(repeating:"gg",count:20))}
        rejects("hash type"){_ = try BootDriverPins.decodeHash(12)}
        let noRetain=FakeBootBackend();noRetain.failRetain=true
        rejects("retain failure"){_ = try BootMetadataConnection(service:1,backend:noRetain,pins:pins)}
        check(noRetain.released==0&&noRetain.opens==0,"failed retain owns no service reference")
        let null=FakeBootBackend();rejects("null service"){_ = try BootMetadataConnection(service:0,backend:null,pins:pins)}
        check(null.retained==0,"null service not retained")
        let live=FakeBootBackend();var channel:BootMetadataConnection?=try BootMetadataConnection(service:1,backend:live,pins:pins)
        let binding=try channel!.identityStatus();check(binding.registryID==100&&binding.transportEpoch==9,"identity matches actual USB provider")
        _ = try channel!.identityStatus();check(live.calls==[0,1,1]&&live.counters==[1,2],"metadata selectors only, monotonically sequenced")
        channel!.close();channel!.close();channel=nil;check(live.closes==1&&live.released==1,"connection and service consumed once")
        for part in 0..<7 {
            let b=FakeBootBackend(),good=b.identityValue
            b.identityValue=BootServiceIdentity(serviceRegistryID:part==0 ? 0:good.serviceRegistryID,interfaceRegistryID:part==1 ? 0:good.interfaceRegistryID,userClass:part==2 ? "Other":good.userClass,serverName:part==3 ? "Other":good.serverName,codeHash:part==4 ? Data(repeating:2,count:20):good.codeHash,networkService:part != 5,usbInterface:part != 6)
            rejects("foreign service \(part)"){_ = try BootMetadataConnection(service:1,backend:b,pins:pins)}
            check(b.opens==0&&b.released==1,"identity denied before open")
        }
        for handle:UInt32 in [0,2] {
            let b=FakeBootBackend();b.openStatus = -1;b.openHandle=handle
            rejects("failed/partial open"){_ = try BootMetadataConnection(service:1,backend:b,pins:pins)}
            check(b.closes==(handle==0 ? 0:1)&&b.released==1,"partial connection cleanup")
        }
        let zero=FakeBootBackend();zero.openHandle=0;rejects("success without connection"){_ = try BootMetadataConnection(service:1,backend:zero,pins:pins)}
        for step in [1,2,3] {
            let b=FakeBootBackend();b.failSnapshotAt=step
            rejects("snapshot failure \(step)"){_ = try BootMetadataConnection(service:1,backend:b,pins:pins)}
            check(b.released==1&&b.closes==(step==1 ? 0:1),"snapshot cleanup")
        }
        for step in [2,3] {
            let b=FakeBootBackend();b.changedAt=step
            rejects("identity changed during hello"){_ = try BootMetadataConnection(service:1,backend:b,pins:pins)}
            check(b.closes==1&&b.released==1,"changed service closed")
        }
        for mode in 0..<5 {
            let b=FakeBootBackend()
            if mode==0{b.callStatus = -5};if mode==1{b.outputSize=137};if mode==2{b.outputSize=135};if mode==3{b.shortReply=true};if mode==4{b.badHello=true}
            rejects("invalid hello \(mode)"){_ = try BootMetadataConnection(service:1,backend:b,pins:pins)}
            check(b.calls==[0]&&b.closes==1&&b.released==1,"hello failure is not retried")
        }
        for mode in 0..<4 {
            let b=FakeBootBackend();let c=try BootMetadataConnection(service:1,backend:b,pins:pins)
            if mode==0{b.mutateReply=true};if mode==1{b.callStatus = -6};if mode==2{b.changedAt=4};if mode==3{b.changedAt=5}
            rejects("status failure \(mode)"){_ = try c.identityStatus()}
            let calls=b.calls.count;rejects("closed status cannot reopen"){_ = try c.identityStatus()}
            check(b.calls.count==calls&&b.closes==1&&b.released==1,"no status resubmission")
        }
        let closeFailed=FakeBootBackend();closeFailed.closeStatus = -7
        var c:BootMetadataConnection?=try BootMetadataConnection(service:1,backend:closeFailed,pins:pins);c!.close();check(c!.closeError == -7,"close RPC error retained");c=nil;check(closeFailed.closes==1,"close error does not double-release right")
        let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
        let store=try BootSessionStore(directory:dir),hello=FakeBootBackend().hello
        let lease=try store.prepare(binding:hello.deviceBinding(),connectionNonce:hello.nonce)
        let bytes=try Data(contentsOf:dir.appendingPathComponent("boot-session.json"))
        let admission=try store.admission(for:lease,connectionNonce:hello.nonce)
        let request=try BootPreparedRequest(admission:admission,hello:hello,request:1)
        let frame=try BootIPCFrame.decode(request.bytes)
        check(frame.kind == .prepare&&frame.generation==lease.generation&&frame.digest==Data(SHA256.hash(data:bytes)),"request carries persisted DIRTY digest")
        var leaseIdentity=frame;leaseIdentity.instance=frame.lease
        check(try! leaseIdentity.deviceBinding().serviceInstance==lease.id,"lease UUID wire order")
        rejects("one prepared envelope per admission"){_ = try BootPreparedRequest(admission:admission,hello:hello,request:2)}
        rejects("one admission per lease"){_ = try store.admission(for:lease,connectionNonce:hello.nonce)}
        check(frame.nonce==hello.nonce&&frame.registry==100&&frame.epoch==9,"lease bound to live handshake")
        check(try! Data(contentsOf:dir.appendingPathComponent("boot-session.json"))==bytes,"admission does not rewrite durable state")
        var other=hello;other.nonce[0]^=1;rejects("lease cannot migrate connections"){_ = try BootPreparedRequest(admission:admission,hello:other,request:1)}
        other=hello;other.instance[0]^=1;rejects("lease cannot migrate instances"){_ = try BootPreparedRequest(admission:admission,hello:other,request:1)}
        rejects("foreign nonce receipt"){_ = try store.admission(for:lease,connectionNonce:Data(other.nonce.map{$0^1}))}
        rejects("zero counter"){_ = try BootPreparedRequest(admission:admission,hello:hello,request:0)}
        check(real.call(999,selector:2,input:request.bytes).status != 0,"sealed prepare cannot pass metadata backend")
        let report=BootBoundaryReport(lease:lease,awaitingCommit:true,coldVerified:true,firmwareFrames:212,bbWrites:174,firmwareControl:0xc000022,bbControl:0x300007,windowsRestored:true,quietMicroseconds:250000,quietAgeAtDrainAcceptanceMicroseconds:0,discardedBuffers:0,pending:0,cancellations:0,controlPending:false,h2cSubmissions:0)
        _ = try store.commit(report)
        rejects("no admission after CLEAN commit"){_ = try store.admission(for:lease,connectionNonce:hello.nonce)}
        let restartDir=try temporary();defer{try? FileManager.default.removeItem(at:restartDir)}
        var original:BootSessionStore?=try BootSessionStore(directory:restartDir)
        let interrupted=try original!.prepare(binding:hello.deviceBinding(),connectionNonce:hello.nonce);original=nil
        let reopened=try BootSessionStore(directory:restartDir)
        rejects("nonce persisted but capability not restored"){_ = try reopened.admission(for:interrupted,connectionNonce:hello.nonce)}
        rejects("dirty nonce session cannot reprepare"){_ = try reopened.prepare(binding:hello.deviceBinding(),connectionNonce:hello.nonce)}
        let legacyDir=try temporary();defer{try? FileManager.default.removeItem(at:legacyDir)}
        let legacy=try BootSessionStore(directory:legacyDir),legacyLease=try legacy.prepare(binding:hello.deviceBinding())
        rejects("nonce-less legacy lease cannot mint IPC admission"){_ = try legacy.admission(for:legacyLease,connectionNonce:hello.nonce)}
        for nonce in [Data(),Data(repeating:0,count:16),Data(repeating:1,count:15)] {
            let invalidDir=try temporary();defer{try? FileManager.default.removeItem(at:invalidDir)}
            let invalid=try BootSessionStore(directory:invalidDir)
            rejects("invalid nonce before DIRTY"){_ = try invalid.prepare(binding:hello.deviceBinding(),connectionNonce:nonce)}
            check(!FileManager.default.fileExists(atPath:invalidDir.appendingPathComponent("boot-session.json").path),"no reservation for invalid nonce")
        }
        print("Boot metadata connector: \(checks) checks; pinned identity, partial open, bounds, no retry, close ownership and durable nonce/lease binding passed; simulated IOKit only")
    }
}
