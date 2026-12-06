import Foundation

final class ObservationBackend:BootObservationBackend {
    var observationAvailable=true
    var closes=0,releases=0,queries=[UInt64](),selectors=[UInt32](),snapshots=0
    var corrupt=false,short=false,status:Int32=0,changedAt=0
    var onQuery:()->Void = {}
    var raw:Data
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
