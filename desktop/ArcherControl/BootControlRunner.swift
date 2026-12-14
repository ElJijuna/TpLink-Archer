import Foundation
private enum BootWorkerMode {case fresh,recovery}

// Keeps the committed control connection and the journal lock alive for an
// explicit future handoff. Closing is asynchronous, never forced or retried.
private final class BootControlCleanup {
    let lock=NSLock();var result:Int32?
}
final class BootControlSuccess {
    let receipt:PersistentBootCommit
    private let lock=NSLock()
    private let cleanup=BootControlCleanup()
    var closeResult:Int32? {cleanup.lock.lock();defer{cleanup.lock.unlock()};return cleanup.result}
    private var connection:BootControlConnection?,store:BootSessionStore?
    var closeRequested:Bool {lock.lock();defer{lock.unlock()};return connection==nil}
    fileprivate init(connection:BootControlConnection,store:BootSessionStore,receipt:PersistentBootCommit){self.connection=connection;self.store=store;self.receipt=receipt}
    func close(){
        lock.lock();let held=connection,journal=store;connection=nil;store=nil;lock.unlock()
        if let held=held {let state=cleanup;DispatchQueue.global(qos:.userInitiated).async{held.close();state.lock.lock();state.result=held.closeError;state.lock.unlock();withExtendedLifetime(journal){}}}
    }
    deinit{close()}
}
final class BootControlJob {
    private let lock=NSLock()
    private let lifetime:BootControlLifetime
    private let scheduler:BootDeadlineScheduler
    private var reported=false,retired=false,closeFault:Int32=0
    private var progress:BootControlPhase?
    var lastPhase:BootControlPhase? {lock.lock();defer{lock.unlock()};return progress}
    private func phase(_ value:BootControlPhase){
        lock.lock();progress=value
        if value == .prepared {reservationWindowOpen=false;reservationDeadline?.cancel();reservationDeadline=nil}
        lock.unlock()
    }
    private func recordClose(_ error:Int32){lock.lock();if closeFault==0{closeFault=error};lock.unlock()}
    var closeError:Int32 {lock.lock();defer{lock.unlock()};return closeFault}
    private var deadline:BootDeadlineToken?
    private var reservationDeadline:BootDeadlineToken?,reservationWindowOpen=false
    private let callbackQueue:DispatchQueue
    private let completion:(Result<BootControlSuccess,Error>)->Void
    private let deadlineAt:UInt64,pollInterval:TimeInterval
    var workerRetired:Bool {lock.lock();defer{lock.unlock()};return retired}
    var awaitingRetirement:Bool {lock.lock();defer{lock.unlock()};return reported && !retired}
    fileprivate init(deadlineAt:UInt64,pollInterval:TimeInterval,scheduler:BootDeadlineScheduler,callbackQueue:DispatchQueue,completion:@escaping(Result<BootControlSuccess,Error>)->Void){
        self.deadlineAt=deadlineAt;self.pollInterval=pollInterval;self.scheduler=scheduler;self.lifetime=BootControlLifetime(now:{scheduler.now});self.callbackQueue=callbackQueue;self.completion=completion
    }
    private func publish(_ result:Result<BootControlSuccess,Error>,stop:Bool,onlyDuringReservation:Bool=false)->Bool {
        lock.lock();guard !reported,(!onlyDuringReservation || reservationWindowOpen) else{lock.unlock();return false}
        reported=true;if stop{lifetime.stop()};deadline?.cancel();deadline=nil
        reservationWindowOpen=false;reservationDeadline?.cancel();reservationDeadline=nil;lock.unlock()
        callbackQueue.async{self.completion(result)};return true
    }
    private func publishSuccess(connection:BootControlConnection,store:BootSessionStore,receipt:PersistentBootCommit)->Bool {
        lock.lock();guard !reported else{lock.unlock();return false}
        do{try lifetime.check()}catch{
            reported=true;lifetime.stop();deadline?.cancel();deadline=nil;reservationWindowOpen=false;reservationDeadline?.cancel();reservationDeadline=nil;lock.unlock()
            callbackQueue.async{self.completion(.failure(error))};return false
        }
        let success=BootControlSuccess(connection:connection,store:store,receipt:receipt)
        reported=true;deadline?.cancel();deadline=nil;reservationWindowOpen=false;reservationDeadline?.cancel();reservationDeadline=nil;lock.unlock()
        callbackQueue.async{self.completion(.success(success))};return true
    }
    func cancel(){_ = publish(.failure(BootControlError.cancelled),stop:true)}
    private func armReservation(_ at:UInt64){
        lock.lock();guard !reported else{lock.unlock();return};reservationWindowOpen=true;lock.unlock()
        let token=scheduler.schedule(at:at){[weak self] in guard let self=self else{return};_ = self.publish(.failure(BootControlError.timeout),stop:true,onlyDuringReservation:true)}
        lock.lock();if reported || !reservationWindowOpen{token.cancel()}else{reservationDeadline=token};lock.unlock()
    }
    fileprivate func launch(mode:BootWorkerMode,service:UInt32,store:BootSessionStore,backend:BootControlBackend,policy:BootControlPolicy,workerReturned:@escaping()->Void){
        lifetime.arm(deadlineAt)
        let timer=scheduler.schedule(at:deadlineAt){[weak self] in guard let self=self else{return};_ = self.publish(.failure(BootControlError.timeout),stop:true)}
        lock.lock();if reported{timer.cancel()}else{deadline=timer};lock.unlock()
        DispatchQueue.global(qos:.userInitiated).async {[self] in
            var connection:BootControlConnection?
            defer{
                connection?.close() // May block: keep ownership until native close really returns.
                let closeError=connection?.closeError ?? 0
                workerReturned();self.lock.lock();if self.closeFault==0{self.closeFault=closeError};self.retired=true;self.lock.unlock()
            }
            do{
                try self.lifetime.check()
                let clock=self.scheduler // Do not retain the job through a successful connection.
                let c=try BootControlConnection(service:service,backend:backend,policy:policy,lifetime:self.lifetime,now:{clock.now},onRecoveryDeadline:{[weak self] in self?.armReservation($0)},onCloseResult:{[weak self] in self?.recordClose($0)},onPhase:{[weak self] in self?.phase($0)});connection=c
                switch mode {
                case .fresh:try c.begin(store:store)
                case .recovery:try c.reserveRecovery(store:store);try self.lifetime.check();try c.activateRecovery()
                }
                while try !c.pollBoundary(){
                    try self.lifetime.check();_ = self.lifetime.wake.wait(timeout:.now()+self.pollInterval);try self.lifetime.check()
                }
                let receipt=try c.commit(store:store)
                try self.lifetime.check()
                if self.publishSuccess(connection:c,store:store,receipt:receipt){connection=nil}

            }catch{_ = self.publish(.failure(error),stop:true)}
        }
    }
}
final class BootControlRunner {
    private let lock=NSLock()
    private var active:BootControlJob?
    func start(service:UInt32,store:BootSessionStore,backend:BootControlBackend=IOKitBootControlBackend(),policy:BootControlPolicy = .compiled,
               timeout:TimeInterval=180,pollInterval:TimeInterval=0.1,callbackQueue:DispatchQueue = .main,scheduler:BootDeadlineScheduler=SystemBootDeadlines.shared,
               completion:@escaping(Result<BootControlSuccess,Error>)->Void) throws -> BootControlJob {
        try start(mode:.fresh,service:service,store:store,backend:backend,policy:policy,timeout:timeout,pollInterval:pollInterval,callbackQueue:callbackQueue,scheduler:scheduler,completion:completion)
    }
    func startRecovery(service:UInt32,store:BootSessionStore,backend:BootRecoveryControlBackend=IOKitBootRecoveryControlBackend(),policy:BootControlPolicy = .compiled,
               timeout:TimeInterval=180,pollInterval:TimeInterval=0.1,callbackQueue:DispatchQueue = .main,scheduler:BootDeadlineScheduler=SystemBootDeadlines.shared,
               completion:@escaping(Result<BootControlSuccess,Error>)->Void) throws -> BootControlJob {
        guard BootSessionStore.recoveryTransactionsAvailable,backend.recoveryCommandsAvailable else{throw BootControlError.disabled}
        return try start(mode:.recovery,service:service,store:store,backend:backend,policy:policy,timeout:timeout,pollInterval:pollInterval,callbackQueue:callbackQueue,scheduler:scheduler,completion:completion)
    }
    private func start(mode:BootWorkerMode,service:UInt32,store:BootSessionStore,backend:BootControlBackend,policy:BootControlPolicy,
               timeout:TimeInterval,pollInterval:TimeInterval,callbackQueue:DispatchQueue,scheduler:BootDeadlineScheduler,
               completion:@escaping(Result<BootControlSuccess,Error>)->Void) throws -> BootControlJob {
        guard timeout.isFinite,timeout>=0.001,timeout<=600,pollInterval.isFinite,pollInterval>=0.01,pollInterval<=1 else{throw BootControlError.invalidDeadline}
        guard policy.enabled,policy.pins.configured,backend.bootCommandsAvailable else{throw BootControlError.disabled}
        let (deadlineAt,overflow)=scheduler.now.addingReportingOverflow(UInt64(timeout*1_000_000_000));guard !overflow else{throw BootControlError.invalidDeadline}
        lock.lock();guard active==nil else{lock.unlock();throw BootControlError.busy}
        let job=BootControlJob(deadlineAt:deadlineAt,pollInterval:pollInterval,scheduler:scheduler,callbackQueue:callbackQueue,completion:completion);active=job;lock.unlock()
        job.launch(mode:mode,service:service,store:store,backend:backend,policy:policy){[weak self,weak job] in
            guard let self=self else{return};self.lock.lock();if self.active===job{self.active=nil};self.lock.unlock()
        }
        return job
    }
    deinit{active?.cancel()}
}
