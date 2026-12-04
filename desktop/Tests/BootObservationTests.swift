import Foundation

final class ObservationBackend:BootObservationBackend {
    var observationAvailable=true
    var closes=0,releases=0,queries=[UInt64](),selectors=[UInt32](),snapshots=0
    var corrupt=false,short=false,status:Int32=0,changedAt=0
    var onQuery:()->Void = {}
    let raw:Data
    let hello:BootIPCFrame
    init() throws {
        raw=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-observation-stage207.bin"))
        var h=try BootControlsObservation.decode(raw).identity;h.kind = .hello;h.request=0;hello=h
    }
    func retainService(_ service:UInt32) throws {}
    func releaseService(_ service:UInt32){releases+=1}
    func identity(_ service:UInt32) throws -> BootServiceIdentity {
        snapshots+=1
        return BootServiceIdentity(serviceRegistryID:snapshots==changedAt ? 301:300,interfaceRegistryID:hello.registry,userClass:"ArcherUSB",serverName:"local.archer.control.driver",codeHash:Data(repeating:1,count:20),networkService:true,usbInterface:true)
    }
    func open(_ service:UInt32)->BootOpenResult {BootOpenResult(status:0,connection:2)}
    func close(_ connection:UInt32)->Int32 {closes+=1;return 0}
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
        selectors.append(selector)
        if selector==0{return BootCallResult(status:0,bytes:try! hello.encoded(),actual:136)}
        let f=try! BootIPCFrame.decode(input);queries.append(f.request)
        if selector==1{return BootCallResult(status:0,bytes:input,actual:136)}
        onQuery()
        var bytes=raw
        for i in 0..<8{bytes[16+i]=UInt8(truncatingIfNeeded:f.request>>(8*i))}
        if corrupt{bytes[56]^=1};if short{bytes.removeLast()}
        return BootCallResult(status:status,bytes:bytes,actual:bytes.count)
    }
}
@main struct BootObservationTests {
    static var checks=0
    static func check(_ value:Bool,_ label:String){checks+=1;precondition(value,label)}
    static func rejects(_ label:String,_ body:() throws ->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static let pins=BootDriverPins(hashes:[Data(repeating:1,count:20)])
    static func main() throws {
        let raw=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-observation-stage207.bin"))
        let golden=try BootControlsObservation.decode(raw)
        check(golden.classification == .coldControlsOnly && golden.elapsedMicroseconds==1200,"independent fixture")
        for size in 0..<176{rejects("truncated report"){_ = try BootControlsObservation.decode(Data(raw.prefix(size)))}}
        rejects("not a command"){_ = try BootIPCFrame.decode(raw)}
        for at in [0,8,10,12,72,88,96,104,136,140,144,149]{var bad=raw;bad[at]^=0xff;rejects("malformed field"){_ = try BootControlsObservation.decode(bad)}}
        for i in 0..<6 {var bad=raw;for j in 0..<4{bad[144+4*i+j]=UInt8(truncatingIfNeeded:UInt32(0xdeadbeef)>>(8*j))};rejects("sentinel"){_ = try BootControlsObservation.decode(bad)}}
        var slow=raw
        for j in 0..<8{slow[168+j]=UInt8(truncatingIfNeeded:UInt64(1500001)>>(8*j))}
        rejects("native duration budget"){_ = try BootControlsObservation.decode(slow)}
        let real=IOKitBootObservationBackend()
        check(!real.observationAvailable,"real observation disabled")
        for selector:UInt32 in [2,3,4,5,6,7]{check(real.call(0,selector:selector,input:Data()).status != 0,"no native RPC through disabled/unknown selector")}
        do {
            let b=try ObservationBackend();rejects("no production pins"){_ = try BootMetadataConnection(service:1,backend:b)}
            check(b.selectors.isEmpty,"no discovery-derived pins")
        }
        do {
            let b=try ObservationBackend(),c=try BootMetadataConnection(service:1,backend:b,pins:pins)
            _ = try c.identityStatus();let r=try c.observeBootControls();_ = try c.identityStatus();_ = try c.observeBootControls()
            check(r.classification == .coldControlsOnly,"fixed observation")
            check(b.selectors==[0,1,6,1,6] && b.queries==[1,2,3,4],"one shared counter with metadata")
            c.close();c.close();check(b.closes==1 && b.releases==1,"rights closed once")
        }
        do {
            let b=try ObservationBackend(),c=try BootMetadataConnection(service:1,backend:b,pins:pins);b.observationAvailable=false
            rejects("unavailable observation"){_ = try c.observeBootControls()}
            _ = try c.identityStatus();check(b.queries==[1],"denial does not consume counter")
        }
        for mode in 0..<5 {
            let b=try ObservationBackend(),c=try BootMetadataConnection(service:1,backend:b,pins:pins)
            if mode==0{b.corrupt=true};if mode==1{b.short=true};if mode==2{b.status = -7};if mode==3{b.changedAt=4};if mode==4{b.changedAt=5}
            rejects("uncertain observation"){_ = try c.observeBootControls()}
            rejects("failed observation closes permanently"){_ = try c.observeBootControls()}
            check(b.closes==1 && b.releases==1 && b.selectors.filter{$0==6}.count<=1,"no replay after failure")
        }
        for end:UInt64 in [99,2_000_000_101] {
            var time:UInt64=100
            let b=try ObservationBackend(),c=try BootMetadataConnection(service:1,backend:b,pins:pins,now:{time})
            b.onQuery={time=end}
            rejects("late or regressed host clock"){_ = try c.observeBootControls()}
            check(b.closes==1 && b.releases==1,"stale observation releases rights")
        }
        print("Boot observation Swift: \(checks) checks; strict codec, pinned session/counter, failure closure, disabled production backend; no real USB")
    }
}
