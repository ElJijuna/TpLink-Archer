import Foundation
private final class ProductionRecoveryProbe:BootRecoveryControlBackend {
    var bootCommandsAvailable:Bool{true}
    var recoveryCommandsAvailable:Bool{true}
    func retainService(_ s:UInt32)throws{fatalError("production recovery retained a service")}
    func releaseService(_ s:UInt32){fatalError("unexpected release")}
    func identity(_ s:UInt32)throws->BootServiceIdentity{fatalError("production recovery read identity")}
    func open(_ s:UInt32)->BootOpenResult{fatalError("production recovery opened IOKit")}
    func close(_ s:UInt32)->Int32{fatalError("unexpected close")}
    func call(_ s:UInt32,selector:UInt32,input:Data)->BootCallResult{fatalError("production recovery submitted a command")}
}
@main struct BootRecoveryProductionTests {
    static func main() throws {
        precondition(!BootSessionStore.recoveryTransactionsAvailable)
        let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-production-worker-\(UUID())")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? FileManager.default.removeItem(at:root)}
        let store=try BootSessionStore(directory:root),runner=BootControlRunner()
        let policy=BootControlPolicy(enabled:true,pins:BootDriverPins(hashes:[Data(repeating:1,count:20)]))
        do{_ = try runner.startRecovery(service:1,store:store,backend:ProductionRecoveryProbe(),policy:policy,completion:{_ in fatalError("production worker launched")});fatalError("production recovery accepted")}
        catch BootControlError.disabled {}catch{fatalError("unexpected production admission failure")}
        let state=try store.snapshot();precondition(state.phase == .empty)
        print("Production recovery: disabled; worker denied before IOKit; test mint API unavailable")
    }
}
