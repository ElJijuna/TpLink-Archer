import Foundation
import IOKit

// Sequential fixed-register observation, not proof of power loss or recovery.
struct BootControlsObservation {
    enum Classification:UInt32 {case inaccessible=0,unsupportedChipCut=1,coldControlsOnly=2,runningControlsOnly=3,unknown=4}
    let identity:BootIPCFrame
    let controls:[UInt32]
    let classification:Classification
    let elapsedMicroseconds:UInt64
    static let byteCount=176
    static func classify(_ v:[UInt32])->Classification {
        guard v.count==6 else{return .inaccessible}
        if v.contains(0xeaeaeaea)||v.contains(0xdeadbeef){return .inaccessible}
        if v[0]&255 != 0x71 || (v[1]>>12)&15 != 1{return .unsupportedChipCut}
        if (v[2]>>26)&15 != 3 || v[2]>>30 != 0{return .unknown}
        if v[3]&0x33==0 && v[5]==0{return .coldControlsOnly}
        if v[2]&0x3f==0x22 && v[3]&7==7 && v[4]&(1<<17)==0{return .runningControlsOnly}
        return .unknown
    }
    static func decode(_ input:Data) throws -> Self {
        guard input.count==byteCount else{throw BootIPCError.malformed}
        let bytes=[UInt8](input)
        func get(_ at:Int,_ n:Int)->UInt64 {var v:UInt64=0;for i in 0..<n{v |= UInt64(bytes[at+i])<<(8*i)};return v}
        guard get(10,2)==7,get(12,4)==176,get(140,4)==6,
              let classification=Classification(rawValue:UInt32(get(136,4))) else{throw BootIPCError.malformed}
        var common=Data(bytes[0..<136]);common[10]=2;common[11]=0;common[12]=136;common[13]=0;common[14]=0;common[15]=0
        let identity=try BootIPCFrame.decode(common)
        let controls=(0..<6).map{UInt32(get(144+4*$0,4))},elapsed=get(168,8)
        guard classification != .inaccessible,classification==classify(controls),elapsed<=1500000 else{throw BootIPCError.malformed}
        return Self(identity:identity,controls:controls,classification:classification,elapsedMicroseconds:elapsed)
    }
}
protocol BootObservationBackend:BootMetadataBackend {var observationAvailable:Bool{get}}
final class IOKitBootObservationBackend:BootObservationBackend {
    private let metadata=IOKitBootMetadataBackend()
    let observationAvailable=false
    func retainService(_ service:UInt32) throws {try metadata.retainService(service)}
    func releaseService(_ service:UInt32){metadata.releaseService(service)}
    func identity(_ service:UInt32) throws -> BootServiceIdentity {try metadata.identity(service)}
    func open(_ service:UInt32)->BootOpenResult {metadata.open(service)}
    func close(_ connection:UInt32)->Int32 {metadata.close(connection)}
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
        if selector<=1{return metadata.call(connection,selector:selector,input:input)}
        guard selector==6,observationAvailable else{return BootCallResult(status:kIOReturnUnsupported,bytes:Data(),actual:0)}
        guard connection != 0,let frame=try? BootIPCFrame.decode(input),frame.kind == .status else{return BootCallResult(status:kIOReturnBadArgument,bytes:Data(),actual:0)}
        var output=Data(count:BootControlsObservation.byteCount),actual=output.count
        let status=output.withUnsafeMutableBytes { out in input.withUnsafeBytes { source in
            IOConnectCallStructMethod(connection,selector,source.baseAddress,input.count,out.baseAddress,&actual)
        }}
        return BootCallResult(status:status,bytes:status==0 && actual==output.count ? output:Data(),actual:actual)
    }
}
