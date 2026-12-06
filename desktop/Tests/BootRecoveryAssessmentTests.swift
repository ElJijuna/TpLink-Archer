import Foundation

private final class RecoveryInventory:BootUSBInventoryBackend {
    var entries=[BootUSBDevice(id:10,interfaces:[11],mode:.wifi)]
    var failed=false
    func devices() throws -> [BootUSBDevice] {if failed{throw BootUSBObservationError.incomplete("injected")};return entries}
}
@main struct BootRecoveryAssessmentTests {
    static var checks=0
    static func check(_ value:Bool,_ label:String){checks+=1;precondition(value,label)}
    static func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static let pins=BootDriverPins(hashes:[Data(repeating:1,count:20)])
    static func main() throws {
        for mode in 0..<10 {
            let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-assessment-\(UUID())")
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer{try? FileManager.default.removeItem(at:root)}
            let backend=try ObservationBackend(),inventory=RecoveryInventory()
            let prior=BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:mode==4 ? try backend.hello.deviceBinding().serviceInstance:UUID())
            var initial:BootSessionStore?=try BootSessionStore(directory:root)
            _ = try initial!.prepare(binding:prior)
            let before=try Data(contentsOf:root.appendingPathComponent("boot-session.json"))
            let store:BootSessionStore
            if mode==1 {store=initial!;initial=nil}else{initial=nil;store=try BootSessionStore(directory:root)}
            var time:UInt64=0
            let observer=try BootUSBObservation(priorInterface:11,backend:inventory,now:{time})
            inventory.entries=[]
            for _ in 0...5 {time+=1_000_000_000;_ = try observer.poll()}
            let interfaces:Set<UInt64>=mode==3 ? [999]:[backend.hello.registry]
            inventory.entries=[BootUSBDevice(id:20,interfaces:interfaces,mode:mode==2 ? .installer:.wifi)]
            time+=1
            if mode==5 {
                backend.onQuery={inventory.entries=[BootUSBDevice(id:30,interfaces:interfaces,mode:.wifi)]}
            }
            if mode==6 {backend.onQuery={inventory.entries=[]}}
            if mode==7 {backend.onQuery={inventory.failed=true}}
            if mode==8 {backend.onQuery={backend.corrupt=true}}
            if mode==9 {backend.onQuery={backend.raw[136]=4;backend.raw[164]=1}}
            let connection=try BootMetadataConnection(service:1,backend:backend,pins:pins)
            defer{connection.close()}
            if mode==0 || mode==9 {
                let value=try BootRecoveryAssessment.inspect(store:store,observation:observer,connection:connection)
                check(value.previousBinding==prior && value.previousGeneration==1,"previous journal identity")
                check(value.candidateDeviceID==20 && value.candidateBinding.registryID==backend.hello.registry,"candidate correlated with signed session fixture")
                check(value.classification == (mode==0 ? .coldControlsOnly:.unknown),"actual classification reported without recovery")
                check(value.previousRecordSHA256 == (try store.snapshot()).recordSHA256,"exact previous record hash")
            }else{
                rejects("mismatched/uncertain evidence \(mode)"){_ = try BootRecoveryAssessment.inspect(store:store,observation:observer,connection:connection)}
                if mode==1 || mode==2 {check(!backend.selectors.contains(6),"reject before register query")}
                if mode>=2 {inventory.failed=false;rejects("failed correlation invalidates observer"){_ = try observer.poll()}}
            }
            check(try Data(contentsOf:root.appendingPathComponent("boot-session.json"))==before,"journal bytes preserved")
            check(try store.snapshot().phase == .dirty,"assessment never clears DIRTY")
            rejects("no lease reuse after assessment"){_ = try store.prepare(binding:BootDeviceBinding(registryID:1000,transportEpoch:2,serviceInstance:UUID()))}
        }
        do {
            let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-empty-\(UUID())")
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer{try? FileManager.default.removeItem(at:root)}
            let store=try BootSessionStore(directory:root),backend=try ObservationBackend(),inventory=RecoveryInventory()
            let observer=try BootUSBObservation(priorInterface:11,backend:inventory)
            let connection=try BootMetadataConnection(service:1,backend:backend,pins:pins);defer{connection.close()}
            rejects("empty record cannot enter DIRTY assessment"){_ = try BootRecoveryAssessment.inspect(store:store,observation:observer,connection:connection)}
            let lease=try store.prepare(binding:BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:UUID()))
            _ = try store.commit(BootBoundaryReport(lease:lease,awaitingCommit:true,coldVerified:true,firmwareFrames:212,bbWrites:174,firmwareControl:0xc000022,bbControl:0x300007,windowsRestored:true,quietMicroseconds:250000,quietAgeAtDrainAcceptanceMicroseconds:0,discardedBuffers:0,pending:0,cancellations:0,controlPending:false,h2cSubmissions:0))
            rejects("CLEAN record is not adopted as DIRTY recovery"){_ = try BootRecoveryAssessment.inspect(store:store,observation:observer,connection:connection)}
            check(backend.selectors==[0],"record preconditions precede hardware observation")
        }
        print("Boot recovery assessment: \(checks) checks; candidate/session/journal correlation, rejection and unchanged DIRTY; simulated registry and IOKit only")
    }
}
