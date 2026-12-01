import Foundation

// Boundary messages use tag6/192 bytes. The embedded identity uses prepare's
// lease layout; the 136-byte command decoder intentionally rejects this message.
struct BootBoundaryMessage {
    let identity:BootIPCFrame
    let firmwareFrames:UInt32,bbWrites:UInt32,firmwareControl:UInt32,bbControl:UInt32,discarded:UInt32
    let quiet:UInt64,ageAtAcceptance:UInt64
    static let byteCount=192
    static func decode(_ input:Data) throws -> Self {
        guard input.count==byteCount else {throw BootIPCError.malformed}
        let bytes=[UInt8](input)
        func get(_ at:Int,_ n:Int)->UInt64 {var v:UInt64=0;for i in 0..<n{v |= UInt64(bytes[at+i])<<(8*i)};return v}
        guard get(10,2)==6,get(12,4)==192,get(136,4)==7,
              get(156,4)==0,get(160,4)==0,get(164,4)==0,get(172,4)==0 else {throw BootIPCError.malformed}
        var common=Data(bytes[0..<136]);common[10]=3;common[11]=0;common[12]=136;common[13]=0;common[14]=0;common[15]=0
        let identity=try BootIPCFrame.decode(common)
        let frames=UInt32(get(140,4)),bb=UInt32(get(144,4)),fw=UInt32(get(148,4)),control=UInt32(get(152,4)),discarded=UInt32(get(168,4)),quiet=get(176,8),age=get(184,8)
        guard frames==212,bb==174,fw & 0xc00003f == 0xc000022,control & 0x300007 == 0x300007,
              discarded<=1024,quiet>=250000,quiet<=3000000,age<=10000 else {throw BootIPCError.malformed}
        return Self(identity:identity,firmwareFrames:frames,bbWrites:bb,firmwareControl:fw,bbControl:control,discarded:discarded,quiet:quiet,ageAtAcceptance:age)
    }
    func report(admission:PersistentBootAdmission,hello:BootIPCFrame,request:UInt64) throws -> BootBoundaryReport {
        guard hello.kind == .hello,request>0,identity.request==request,identity.registry==hello.registry,identity.epoch==hello.epoch,
              identity.instance==hello.instance,identity.nonce==hello.nonce,identity.nonce==admission.connectionNonce,
              identity.generation==admission.lease.generation,identity.digest==admission.recordDigest,
              try hello.deviceBinding()==admission.lease.binding else {throw BootIPCError.wrongSession}
        var expected=admission.lease.id.uuid
        guard identity.lease==withUnsafeBytes(of:&expected,{Data($0)}) else {throw BootIPCError.wrongSession}
        return BootBoundaryReport(lease:admission.lease,awaitingCommit:true,coldVerified:true,firmwareFrames:Int(firmwareFrames),bbWrites:Int(bbWrites),firmwareControl:firmwareControl,bbControl:bbControl,windowsRestored:true,quietMicroseconds:quiet,quietAgeAtDrainAcceptanceMicroseconds:ageAtAcceptance,discardedBuffers:Int(discarded),pending:0,cancellations:0,controlPending:false,h2cSubmissions:0)
    }
}
struct BootCommitRequest {
    let bytes:Data
    init(receipt:PersistentBootCommit,hello:BootIPCFrame,request:UInt64) throws {
        guard hello.kind == .hello,request>0,try hello.deviceBinding()==receipt.lease.binding,
              receipt.lease.generation<UInt64.max,receipt.generation==receipt.lease.generation+1,
              receipt.reserved==2,receipt.available==254,receipt.connectionNonce==hello.nonce else {throw BootIPCError.wrongSession}
        let text=Array(receipt.recordSHA256.utf8)
        guard text.count==64 else {throw BootIPCError.malformed}
        func hex(_ c:UInt8)->UInt8? {switch c{case 48...57:return c-48;case 97...102:return c-87;default:return nil}}
        var digest=Data();for i in stride(from:0,to:64,by:2){guard let a=hex(text[i]),let b=hex(text[i+1]) else {throw BootIPCError.malformed};digest.append(a<<4|b)}
        var f=hello;f.kind = .commit;f.request=request;var id=receipt.lease.id.uuid
        f.lease=withUnsafeBytes(of:&id){Data($0)};f.generation=receipt.generation;f.reserved=2;f.available=254;f.digest=digest
        let encoded=try f.encoded();try receipt.consume();bytes=encoded
    }
}
