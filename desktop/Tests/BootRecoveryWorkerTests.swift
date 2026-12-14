import Foundation

@main struct BootRecoveryWorkerTests {
    static var checks=0
    static let policy=BootControlPolicy(enabled:true,pins:BootDriverPins(hashes:[Data(repeating:1,count:20)]))
    static let callbackQueue=DispatchQueue(label:"archer.recovery.worker.tests")
    static func check(_ value:Bool,_ label:String){checks+=1;precondition(value,label)}
    static func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    static func wait(_ semaphore:DispatchSemaphore,_ label:String){check(semaphore.wait(timeout:.now()+10) == .success,label)}
    static func retired(_ job:BootControlJob){let end=DispatchTime.now()+10;while !job.workerRetired && DispatchTime.now()<end{Thread.sleep(forTimeInterval:0.001)};check(job.workerRetired,"worker actually retired")}
    static func root()throws->URL {
        let r=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-recovery-worker-\(UUID())")
        try FileManager.default.createDirectory(at:r,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return r
    }
    static func dirty(_ r:URL)throws {
        let s=try BootSessionStore(directory:r);_ = try s.prepare(binding:BootDeviceBinding(registryID:11,transportEpoch:1,serviceInstance:UUID()),connectionNonce:Data(repeating:41,count:16))
    }
    static func isFailure(_ results:RecoveryWorkerResults){if case .failure = results.first(){checks+=1}else{fatalError("unexpected success")}}
    static func success(_ results:RecoveryWorkerResults)->BootControlSuccess{if case .success(let value)=results.first(){checks+=1;return value};fatalError("unexpected failure")}
    static func runAndRelease(runner:BootControlRunner,store:BootSessionStore,backend:ActivationBackend)throws->RecoveryWorkerWeakOwners {
        let results=RecoveryWorkerResults(),clock=RecoveryWorkerDeadlines(),weakOwners=RecoveryWorkerWeakOwners()
        let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
        wait(results.ready,"implicit cleanup success");retired(job)
        weakOwners.job=job
        if case .success(let session)=results.first(){weakOwners.success=session}else{fatalError("implicit cleanup failed")}
        return weakOwners // Release job, result holder and session without explicit close.
    }
    static func main() throws {
        // Validate the recovery entry itself before admitting any work.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),runner=BootControlRunner()
            for timeout in [0.0,-1.0,Double.infinity,Double.nan,601.0] {
                rejects("invalid recovery deadline"){_ = try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,timeout:timeout,completion:{_ in})}
            }
            backend.recoveryCommandsAvailable=false
            rejects("backend recovery gate before admission"){_ = try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,completion:{_ in})}
            check(backend.selectors.isEmpty,"invalid admission never starts a native call")
        }
        // Entire recovery through the worker, real journal and independent C++ model.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner();backend.pipe=true
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(results.ready,"C++ recovery completion");let committed=success(results);retired(job)
            check(job.lastPhase == .complete && results.count==1,"one committed worker result")
            check(backend.selectors==[0,7,8,3,4] && committed.receipt.available==254,"same session and monotonic full recovery sequence")
            rejects("success retains journal ownership"){_ = try BootSessionStore(directory:r)}
            committed.close();committed.close();wait(backend.model.closed,"asynchronous committed session close")
            let end=DispatchTime.now()+10;while committed.closeResult==nil && DispatchTime.now()<end{Thread.sleep(forTimeInterval:0.001)}
            check(committed.closeResult==0 && backend.model.closeCount==1,"success close consumes right once")
        }
        // Independent reservation deadline must work while RPC7, RPC8 or fsync cannot return.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),runner=BootControlRunner()
            let owners=try runAndRelease(runner:runner,store:store,backend:backend)
            wait(backend.model.closed,"dropping successful owners closes asynchronously")
            check(owners.job==nil && owners.success==nil && backend.model.closeCount==1,"no connection-clock/job/result retention cycle")
        }
        for mode in 0..<6 {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let original=try controlRecord(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner(),backend=try ActivationBackend(r)
            let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
            let store=try BootSessionStore(directory:r,checkpoint:{point in if (mode==2 || mode==5) && point=="state.afterWrite"{entered.signal();allow.wait()}})
            if mode != 2 && mode != 5 {backend.onEffect={selector in if selector==((mode==1 || mode==4) ? 8:7){entered.signal();allow.wait()}}}
            backend.model.blockClose=true;backend.model.closeStatus = -8
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(entered,"admitted operation blocked")
            if mode>=3 && mode<=5{job.cancel();job.cancel()}else{clock.advance(to:2_000_000_001)}
            wait(results.ready,"result published without waiting for operation");isFailure(results)
            check(job.awaitingRetirement && !job.workerRetired,"result is not retirement")
            rejects("normal job cannot overlap pending recovery"){_ = try runner.start(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,completion:{_ in})}
            rejects("recovery cannot overlap pending recovery"){_ = try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,completion:{_ in})}
            allow.signal();wait(backend.model.closeEntered,"late return reaches close only")
            check(!job.workerRetired,"native close still owns resources")
            rejects("pending close keeps journal locked"){_ = try BootSessionStore(directory:r)}
            backend.model.allowClose.signal();retired(job)
            check(job.closeError == -8 && backend.model.closeCount==1,"close error retained, no double close")
            job.cancel();check(results.count==1,"late error/cancel cannot replace result")
            if mode==1 || mode==4{check(backend.selectors==[0,7,8],"late activation never polls or commits")}
            else{check(!backend.selectors.contains(8),"no activation after late reservation or persistence")}
            if mode==0 || mode==3{check(try controlRecord(r)==original,"unacknowledged reservation never writes journal")}
            else{check(controlPhase(r)=="DIRTY","late write remains fenced DIRTY")}
        }
        // Reservation timer is closed when ACK8 is accepted, and cannot cancel later boot.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner()
            let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
            backend.pendingBoundaryPolls=2;var blocked=false
            backend.onEffect={if $0==3 && !blocked{blocked=true;entered.signal();allow.wait()}}
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(entered,"boot query after activation")
            clock.advance(to:3_000_000_001);clock.forceCancelledReservationCallback()
            check(results.count==0,"stale reservation timer cannot cancel boot")
            allow.signal();wait(results.ready,"boot completes past former reservation deadline");let committed=success(results);retired(job)
            check(backend.selectors==[0,7,8,3,3,3,4],"pending echoes advance counters without replaying reserve/activation")
            committed.close();wait(backend.model.closed,"session close")
        }
        // Overall timeout remains active after reservation has been consumed.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner()
            let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
            backend.onEffect={if $0==3{entered.signal();allow.wait()}}
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,timeout:5,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(entered,"post-activation query blocked");clock.advance(to:5_000_000_001);wait(results.ready,"overall deadline still active");isFailure(results)
            allow.signal();retired(job);check(!backend.selectors.contains(4) && results.count==1,"late boundary cannot commit")
        }
        // Deadline at admission and just before RPC7 produce no late submission.
        for scheduleCase in 0..<3 {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let original=try controlRecord(r),store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner()
            if scheduleCase<2{clock.expireOnScheduleNumber=scheduleCase+1}else{clock.advanceWithoutDeliveryOnScheduleNumber=2}
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(results.ready,"immediate scheduled deadline");isFailure(results);retired(job)
            let after=try controlRecord(r);check(!backend.selectors.contains(7) && after==original,"no reservation after scheduled expiry")
        }
        // Timeout during the final commit preserves durable CLEAN and never resends it.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner()
            let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
            backend.onEffect={if $0==4{entered.signal();allow.wait()}}
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,timeout:5,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(entered,"commit blocked after durable CLEAN");clock.advance(to:5_000_000_001);wait(results.ready,"commit timeout published");isFailure(results)
            check(controlPhase(r)=="CLEAN" && job.awaitingRetirement,"no rollback or premature retirement")
            allow.signal();retired(job)
            check(job.lastPhase == .commitUncertain && backend.selectors.filter{$0==4}.count==1 && results.count==1,"commit uncertainty and no replay")
        }
        // An error followed by a blocked close still has an independent watchdog.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner()
            backend.failAt=8;backend.model.blockClose=true
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(backend.model.closeEntered,"failure cleanup close blocked");clock.advance(to:2_000_000_001)
            wait(results.ready,"reservation deadline reports while failure close blocks");isFailure(results);check(job.awaitingRetirement,"failure result retains resources")
            backend.model.allowClose.signal();retired(job);check(results.count==1 && backend.model.closeCount==1,"original late error does not republish")
        }
        // The real system scheduler also publishes while the worker is blocked.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),results=RecoveryWorkerResults(),runner=BootControlRunner()
            let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
            backend.onEffect={if $0==7{entered.signal();allow.wait()}}
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,timeout:10,callbackQueue:callbackQueue,completion:{results.add($0)})
            wait(entered,"system-clock RPC blocked");wait(results.ready,"real independent reservation timer");isFailure(results)
            check(job.awaitingRetirement,"system timer did not force-release worker")
            allow.signal();retired(job);check(!backend.selectors.contains(8),"real-clock late receipt cannot activate")
        }
        // Releasing the owner cancels an admitted job without abandoning its worker.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults()
            var runner:BootControlRunner?=BootControlRunner()
            let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0)
            backend.onEffect={if $0==7{entered.signal();allow.wait()}}
            let job=try runner!.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(entered,"owner release with pending RPC");runner=nil;wait(results.ready,"owner deinit cancellation");isFailure(results)
            check(job.awaitingRetirement,"owner deinit does not free pending work")
            allow.signal();retired(job);check(results.count==1 && !backend.selectors.contains(8),"owner cancellation prevents late activation")
        }
        // The runner becomes available to fresh work after the prior worker retires.
        do {
            let r=try root(),nextRoot=try root();defer{try? FileManager.default.removeItem(at:r);try? FileManager.default.removeItem(at:nextRoot)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner();clock.expireOnScheduleNumber=1
            let first=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(results.ready,"first job expires");retired(first);clock.expireOnScheduleNumber=nil
            let freshStore=try BootSessionStore(directory:nextRoot),freshBackend=try ControlTestBackend(root:nextRoot),nextResult=RecoveryWorkerResults()
            let fresh=try runner.start(service:1,store:freshStore,backend:freshBackend,policy:policy,callbackQueue:callbackQueue,scheduler:clock,completion:{nextResult.add($0)})
            wait(nextResult.ready,"fresh job admitted after recovery retirement");let committed=success(nextResult);retired(fresh);committed.close();wait(freshBackend.closed,"fresh committed close")
        }
        // A blocked open has no connection object to return: close error still reaches job.
        do {
            let r=try root();defer{try? FileManager.default.removeItem(at:r)}
            try dirty(r);let store=try BootSessionStore(directory:r),backend=try ActivationBackend(r),clock=RecoveryWorkerDeadlines(),results=RecoveryWorkerResults(),runner=BootControlRunner()
            backend.model.blockOpen=true;backend.model.blockClose=true;backend.model.closeStatus = -9
            let job=try runner.startRecovery(service:1,store:store,backend:backend,policy:policy,timeout:0.01,callbackQueue:callbackQueue,scheduler:clock,completion:{results.add($0)})
            wait(backend.model.entered,"open blocked");clock.advance(to:10_000_001);wait(results.ready,"open timeout published");backend.model.allow.signal()
            wait(backend.model.closeEntered,"partial open close blocked");check(!job.workerRetired,"initializer retains resources until close")
            backend.model.allowClose.signal();retired(job);check(job.closeError == -9 && backend.model.closeCount==1,"constructor close fault preserved")
        }
        print("Recovery worker: \(checks) checks; C++ full flow, unique results, independent reservation/overall deadlines, cancellation, blocked RPC/fsync/close and retirement; simulated USB only")
    }
}
