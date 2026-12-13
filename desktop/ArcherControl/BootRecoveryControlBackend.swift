import Foundation
import IOKit

final class IOKitBootRecoveryControlBackend:BootRecoveryControlBackend {
    private let control=IOKitBootControlBackend()
    var bootCommandsAvailable:Bool {control.bootCommandsAvailable}
    var recoveryCommandsAvailable:Bool {false}
    func retainService(_ service:UInt32)throws{try control.retainService(service)}
    func releaseService(_ service:UInt32){control.releaseService(service)}
    func identity(_ service:UInt32)throws->BootServiceIdentity{try control.identity(service)}
    func open(_ service:UInt32)->BootOpenResult{control.open(service)}
    func close(_ connection:UInt32)->Int32{control.close(connection)}
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
        if selector<=5{return control.call(connection,selector:selector,input:input)}
        guard recoveryCommandsAvailable,bootCommandsAvailable else{return BootCallResult(status:kIOReturnUnsupported,bytes:Data(),actual:0)}
        guard connection != 0 else{return BootCallResult(status:kIOReturnNotOpen,bytes:Data(),actual:0)}
        let size:Int
        do {
            switch selector {
            case 7:_ = try BootRecoveryReserveMessage.decode(input);size=248
            case 8:_ = try BootRecoveryActivateMessage.decode(input);size=152
            default:return BootCallResult(status:kIOReturnUnsupported,bytes:Data(),actual:0)
            }
        }catch{return BootCallResult(status:kIOReturnBadArgument,bytes:Data(),actual:0)}
        var bytes=Data(count:size),actual=size
        let status=bytes.withUnsafeMutableBytes{out in input.withUnsafeBytes{source in IOConnectCallStructMethod(connection,selector,source.baseAddress,input.count,out.baseAddress,&actual)}}
        return BootCallResult(status:status,bytes:status==0 && actual==size ? bytes:Data(),actual:actual)
    }
}
