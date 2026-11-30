import Foundation

enum BootIPCError:Error {case malformed,wrongSession,unsupported,exhausted}
struct BootIPCFrame:Equatable {
    enum Kind:UInt16 {case hello=1,status=2,prepare=3,commit=4,cancel=5}
    var kind:Kind = .hello
    var request:UInt64=0,registry:UInt64=0,epoch:UInt64=0
    var instance=Data(repeating:0,count:16),nonce=Data(repeating:0,count:16),lease=Data(repeating:0,count:16)
    var generation:UInt64=0
    var reserved:UInt32=0,available:UInt32=0
    var digest=Data(repeating:0,count:32)
    static let byteCount=136
    private var metadata:Bool {lease.allSatisfy{$0==0} && generation==0 && reserved==0 && available==0 && digest.allSatisfy{$0==0}}
    func validate() throws {
        guard registry>0,epoch>0,instance.count==16,nonce.count==16,lease.count==16,digest.count==32,
              instance.contains(where:{$0 != 0}),nonce.contains(where:{$0 != 0}) else {throw BootIPCError.malformed}
        switch kind {
        case .hello:guard request==0 && metadata else {throw BootIPCError.malformed}
        case .status:guard request>0 && metadata else {throw BootIPCError.malformed}
        case .prepare:guard request>0,lease.contains(where:{$0 != 0}),generation>0,reserved==0,available==0,digest.contains(where:{$0 != 0}) else {throw BootIPCError.malformed}
        case .commit:guard request>0,lease.contains(where:{$0 != 0}),generation>0,reserved==2,available==254,digest.contains(where:{$0 != 0}) else {throw BootIPCError.malformed}
        case .cancel:guard request>0,lease.contains(where:{$0 != 0}),generation>0,reserved==0,available==0,digest.allSatisfy({$0==0}) else {throw BootIPCError.malformed}
        }
    }
    func encoded() throws -> Data {
        try validate();var out=Data("ARCHIPC1".utf8)
        func put(_ value:UInt64,_ count:Int){for i in 0..<count{out.append(UInt8(truncatingIfNeeded:value>>(8*i)))}}
        put(1,2);put(UInt64(kind.rawValue),2);put(136,4);put(request,8);put(registry,8);put(epoch,8)
        out.append(instance);out.append(nonce);out.append(lease);put(generation,8);put(UInt64(reserved),4);put(UInt64(available),4);out.append(digest);return out
    }
    static func decode(_ input:Data) throws -> Self {
        guard input.count==byteCount else {throw BootIPCError.malformed}
        let bytes=[UInt8](input)
        guard Array(bytes[0..<8])==Array("ARCHIPC1".utf8) else {throw BootIPCError.malformed}
        func get(_ at:Int,_ n:Int)->UInt64 {var value:UInt64=0;for i in 0..<n{value|=UInt64(bytes[at+i])<<(8*i)};return value}
        guard get(8,2)==1,get(12,4)==136,let kind=Kind(rawValue:UInt16(get(10,2))) else {throw BootIPCError.malformed}
        var f=Self();f.kind=kind;f.request=get(16,8);f.registry=get(24,8);f.epoch=get(32,8)
        f.instance=Data(bytes[40..<56]);f.nonce=Data(bytes[56..<72]);f.lease=Data(bytes[72..<88]);f.generation=get(88,8)
        f.reserved=UInt32(get(96,4));f.available=UInt32(get(100,4));f.digest=Data(bytes[104..<136]);try f.validate();return f
    }
    func deviceBinding() throws -> BootDeviceBinding {
        try validate()
        let b=[UInt8](instance)
        return BootDeviceBinding(registryID:registry,transportEpoch:epoch,serviceInstance:UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])))
    }
}
// Codec/sequence binding only. The caller must establish authenticated OS transport.
// No initializer calls IOKit, opens the persistent store or starts USB boot.
final class BootMetadataPeer {
    let hello:BootIPCFrame
    private var next:UInt64=1
    private var pending:BootIPCFrame?
    init(helloBytes:Data) throws {let f=try BootIPCFrame.decode(helloBytes);guard f.kind == .hello else {throw BootIPCError.wrongSession};hello=f}
    func statusRequest() throws -> Data {
        guard next>0,pending==nil else {throw BootIPCError.exhausted}
        var f=hello;f.kind = .status;f.request=next;let bytes=try f.encoded();pending=f;return bytes
    }
    func acceptStatus(_ bytes:Data) throws {
        guard let expected=pending else {throw BootIPCError.wrongSession}
        let f=try BootIPCFrame.decode(bytes);guard f==expected else {throw BootIPCError.wrongSession}
        pending=nil;next=next==UInt64.max ? 0:next+1
    }
}
