import Foundation
import CryptoKit

final class ActivationClock {
    private let lock=NSLock();private var value:UInt64=0
    func read()->UInt64{lock.lock();defer{lock.unlock()};return value}
    func set(_ time:UInt64){lock.lock();value=time;lock.unlock()}
}
final class ActivationBackend:BootRecoveryControlBackend {
    let model:ControlTestBackend
    var bootCommandsAvailable=true,recoveryCommandsAvailable=true
    var onEffect:((UInt32)->Void)?,failAt:UInt32?,corruptAt:UInt32?
    private var next:UInt64=1,prepared:BootIPCFrame?
    private let lock=NSLock();private var calls=[UInt32]()
    var selectors:[UInt32]{lock.lock();defer{lock.unlock()};return calls}
    var pipe=false
    var pendingBoundaryPolls=0
    private var child:Process?,input:Pipe?,output:Pipe?
    init(_ root:URL)throws{model=try ControlTestBackend(root:root)}
    func retainService(_ s:UInt32)throws{try model.retainService(s)}
    func releaseService(_ s:UInt32){model.releaseService(s)}
    func identity(_ s:UInt32)throws->BootServiceIdentity{try model.identity(s)}
    func open(_ s:UInt32)->BootOpenResult{model.open(s)}
    func close(_ c:UInt32)->Int32{
        if let child=child,child.isRunning{child.terminate();child.waitUntilExit()}
        return model.close(c)
    }
    private func read(_ n:Int)throws->Data {
        var data=Data();while data.count<n{let part=output!.fileHandleForReading.readData(ofLength:n-data.count);guard !part.isEmpty else{throw BootIPCError.malformed};data.append(part)};return data
    }
    func call(_ c:UInt32,selector:UInt32,input bytes:Data)->BootCallResult {
        lock.lock();calls.append(selector);lock.unlock()
        if selector==0{return model.call(c,selector:selector,input:bytes)}
        do {
            let frame:BootIPCFrame
            if selector==7{frame=try BootRecoveryReserveMessage.decode(bytes).query}
            else if selector==8{frame=try BootRecoveryActivateMessage.decode(bytes).prepare}
            else{frame=try BootIPCFrame.decode(bytes)}
            precondition(frame.request==next && frame.nonce==model.hello.nonce);next+=1
            var reply=Data();let persisted=try controlRecord(model.root)
            if selector==7 {
                let reserve=try BootRecoveryReserveMessage.decode(bytes)
                precondition(reserve.prior.bytes.suffix(32)==Data(SHA256.hash(data:persisted)))
            }
            if selector==8 {
                let activation=try BootRecoveryActivateMessage.decode(bytes)
                precondition(activation.ticket==Data(repeating:8,count:16)&&controlPhase(model.root)=="DIRTY")
                precondition(frame.digest==Data(SHA256.hash(data:persisted)));prepared=frame
            }
            if pipe {
                if selector==7 {
                    let p=Process(),i=Pipe(),o=Pipe();p.executableURL=URL(fileURLWithPath:"build/driverkit/driver-boot-recovery-ipc-test");p.arguments=["--pipe"];p.standardInput=i;p.standardOutput=o
                    child=p;input=i;output=o;try p.run()
                }
                try input!.fileHandleForWriting.write(contentsOf:bytes)
                reply=try read(selector==7 ? 248:selector==8 ? 152:selector==3 ? 192:136)
                if selector==4{child!.waitUntilExit();precondition(child!.terminationStatus==0)}
            }else {
                switch selector {
                case 7:
                    reply=bytes;reply[10]=9;reply[12]=248;reply.append(Data(repeating:8,count:16))
                    for i in 0..<8{reply.append(UInt8(truncatingIfNeeded:UInt64(2_000_000)>>(8*i)))}
                case 8:reply=bytes
                case 3:
                    if pendingBoundaryPolls>0{pendingBoundaryPolls-=1;reply=bytes}
                    else{
                        var header=prepared!;header.request=frame.request;reply=try header.encoded();reply[10]=6;reply[12]=192
                        let fixture=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-boundary-stage203.bin"));reply.append(fixture[136..<192])
                    }
                case 4:
                    precondition(controlPhase(model.root)=="CLEAN" && frame.digest==Data(SHA256.hash(data:persisted)));reply=bytes
                default:fatalError("unsupported recovery test command")
                }
            }
            onEffect?(selector)
            if corruptAt==selector{reply[56]^=1}
            return BootCallResult(status:failAt==selector ? -7:0,bytes:reply,actual:reply.count)
        }catch{fatalError("activation fixture: \(error)")}
    }
}
