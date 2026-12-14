import Foundation

// Codecs and a local conservative time budget only. These values do not mint a
// BootRecoveryAuthorization and are not proof of authenticated transport.
struct BootRecoveryPriorMessage:Equatable {
    let bytes:Data
    let registry:UInt64,generation:UInt64
    let instance:Data
    init(_ input:Data) throws {
        guard input.count==88 else{throw BootIPCError.malformed}
        let b=[UInt8](input)
        func get(_ at:Int)->UInt64 {var v:UInt64=0;for i in 0..<8{v |= UInt64(b[at+i])<<(8*i)};return v}
        registry=get(0);generation=get(48);instance=Data(b[16..<32])
        guard registry>0,get(8)>0,generation>0,generation<UInt64.max-1,
              instance.contains(where:{$0 != 0}),b[32..<48].contains(where:{$0 != 0}),b[56..<88].contains(where:{$0 != 0}) else{throw BootIPCError.malformed}
        bytes=Data(b)
    }
}
struct BootRecoveryReserveMessage:Equatable {
    let query:BootIPCFrame
    let prior:BootRecoveryPriorMessage
    static let byteCount=224
    func encoded() throws ->Data {
        try query.validate()
        guard query.kind == .status,query.request<=UInt64.max-3,query.registry != prior.registry,query.instance != prior.instance else{throw BootIPCError.wrongSession}
        var data=try query.encoded();data[10]=8;data[11]=0;data[12]=224;data[13]=0;data[14]=0;data[15]=0;data.append(prior.bytes);return data
    }
    static func decode(_ input:Data) throws ->Self {
        let common=try BootRecoveryWire.common(input,size:byteCount,tag:8,kind:.status)
        let message=Self(query:common,prior:try BootRecoveryPriorMessage(Data([UInt8](input)[136..<224])))
        _ = try message.encoded();return message
    }
}
struct BootRecoveryReceiptMessage {
    let reservation:BootRecoveryReserveMessage
    let ticket:Data
    let grantMicroseconds:UInt64
    static let byteCount=248
    static let nominalGrantMicroseconds:UInt64=2_000_000
    static func decode(_ input:Data) throws ->Self {
        _ = try BootRecoveryWire.common(input,size:byteCount,tag:9,kind:.status)
        let b=[UInt8](input);var reserve=Data(b[0..<224]);reserve[10]=8;reserve[12]=224
        let reservation=try BootRecoveryReserveMessage.decode(reserve),ticket=Data(b[224..<240])
        var grant:UInt64=0;for i in 0..<8{grant |= UInt64(b[240+i])<<(8*i)}
        guard ticket.contains(where:{$0 != 0}),grant==nominalGrantMicroseconds else{throw BootIPCError.malformed}
        return Self(reservation:reservation,ticket:ticket,grantMicroseconds:grant)
    }
}
struct BootRecoveryActivateMessage {
    let prepare:BootIPCFrame
    let ticket:Data
    static let byteCount=152
    func encoded() throws ->Data {
        try prepare.validate()
        guard prepare.kind == .prepare,ticket.count==16,ticket.contains(where:{$0 != 0}) else{throw BootIPCError.malformed}
        var data=try prepare.encoded();data[10]=10;data[11]=0;data[12]=152;data[13]=0;data[14]=0;data[15]=0;data.append(ticket);return data
    }
    static func decode(_ input:Data) throws ->Self {
        let prepare=try BootRecoveryWire.common(input,size:byteCount,tag:10,kind:.prepare)
        let message=Self(prepare:prepare,ticket:Data([UInt8](input)[136..<152]));_ = try message.encoded();return message
    }
}
private enum BootRecoveryWire {
    static func common(_ input:Data,size:Int,tag:UInt8,kind:BootIPCFrame.Kind) throws ->BootIPCFrame {
        guard input.count==size,size>=136 else{throw BootIPCError.malformed}
        let b=[UInt8](input)
        guard b[10]==tag,b[11]==0,Int(b[12])|(Int(b[13])<<8)|(Int(b[14])<<16)|(Int(b[15])<<24)==size else{throw BootIPCError.malformed}
        var common=Data(b[0..<136]);common[10]=UInt8(kind.rawValue);common[11]=0;common[12]=136;common[13]=0;common[14]=0;common[15]=0
        return try BootIPCFrame.decode(common)
    }
}
// The native receipt reports its nominal two-second grant at reservation. Anchor
// the host deadline at request SEND, not receive: the entire RPC/queue/read time
// is deducted, without comparing DriverKit and host absolute clocks.
final class BootRecoveryBudget {
    let receipt:BootRecoveryReceiptMessage
    let deadlineNanoseconds:UInt64
    private var last:UInt64
    private var valid=true
    private let mutex=NSLock()
    init(receiptData:Data,requestData:Data,sentAt:UInt64,receivedAt:UInt64) throws {
        let receipt=try BootRecoveryReceiptMessage.decode(receiptData)
        guard try receipt.reservation.encoded()==requestData else{throw BootIPCError.wrongSession}
        let end=sentAt.addingReportingOverflow(receipt.grantMicroseconds*1000)
        guard !end.overflow,receivedAt>=sentAt,receivedAt<end.partialValue else{throw BootIPCError.exhausted}
        self.receipt=receipt;deadlineNanoseconds=end.partialValue;last=receivedAt
    }
    func remainingNanoseconds(now:UInt64) throws ->UInt64 {
        mutex.lock();defer{mutex.unlock()}
        guard valid,now>=last,now<deadlineNanoseconds else{valid=false;throw BootIPCError.exhausted}
        last=now;return deadlineNanoseconds-now
    }
}
