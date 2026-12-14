import Foundation
import IOKit

struct BootControlPolicy {
    let enabled:Bool
    let pins:BootDriverPins
    // Control pins must identify a reviewed boot-capable release, not merely a metadata driver.
    static let compiled=BootControlPolicy(enabled:false,pins:BootDriverPins(hashes:[]))
}
enum BootControlError:Error {case disabled,wrongPhase,stopped,busy,timeout,cancelled,invalidDeadline}
enum BootControlPhase {case connecting,connected,recoveryReserving,recoveryReserved,recoveryPersisting,recoveryActivating,recoveryUncertain,prepared,waiting,boundaryReady,committing,complete,cancelRequested,abandoned,failed,commitUncertain,closed}
protocol BootControlBackend:BootMetadataBackend {var bootCommandsAvailable:Bool {get}}
protocol BootRecoveryControlBackend:BootControlBackend {var recoveryCommandsAvailable:Bool {get}}
// Constructor is restricted to this file and the connection never exports a
// permit. It is consumed synchronously while the connection owns its mutex.
final class BootRecoveryConnectionPermit {
    let claim:BootRecoveryStoreClaim,binding:BootDeviceBinding,nonce:Data,deadline:UInt64,now:()->UInt64
    private let store:BootSessionStore,verify:()throws->UInt64
    private let lock=NSLock();private var used=false
    fileprivate init(store:BootSessionStore,claim:BootRecoveryStoreClaim,binding:BootDeviceBinding,nonce:Data,deadline:UInt64,now:@escaping()->UInt64,verify:@escaping()throws->UInt64){
        self.store=store;self.claim=claim;self.binding=binding;self.nonce=nonce;self.deadline=deadline;self.now=now;self.verify=verify
    }
    func consume(for store:BootSessionStore)throws->UInt64{
        lock.lock();defer{lock.unlock()}
        guard !used,self.store === store else{throw BootStoreError.wrongLease};used=true;return try verify()
    }
}
final class BootControlLifetime {
    private let lock=NSLock()
    private var stopped=false
    private var expires:UInt64?
    private let now:()->UInt64
    init(now:@escaping()->UInt64={DispatchTime.now().uptimeNanoseconds}){self.now=now}
    let wake=DispatchSemaphore(value:0)
    func arm(_ deadline:UInt64){lock.lock();if expires==nil{expires=deadline};lock.unlock()}
    func stop(){lock.lock();stopped=true;lock.unlock();wake.signal()}
    func check() throws {lock.lock();defer{lock.unlock()};if let expires=expires,now()>=expires{stopped=true;throw BootControlError.timeout};if stopped{throw BootControlError.stopped}}
}
final class IOKitBootControlBackend:BootControlBackend {
    private let metadata=IOKitBootMetadataBackend()
    // Deliberate independent gate; provisioning metadata does not enable boot.
    var bootCommandsAvailable:Bool {false}
    func retainService(_ service:UInt32)throws{try metadata.retainService(service)}
    func releaseService(_ service:UInt32){metadata.releaseService(service)}
    func identity(_ service:UInt32)throws->BootServiceIdentity{try metadata.identity(service)}
    func open(_ service:UInt32)->BootOpenResult{metadata.open(service)}
    func close(_ connection:UInt32)->Int32{metadata.close(connection)}
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
        if selector<=1{return metadata.call(connection,selector:selector,input:input)}
        guard bootCommandsAvailable else{return BootCallResult(status:kIOReturnUnsupported,bytes:Data(),actual:0)}
        guard connection != 0,let f=try? BootIPCFrame.decode(input) else{return BootCallResult(status:kIOReturnBadArgument,bytes:Data(),actual:0)}
        let kind:BootIPCFrame.Kind
        switch selector {case 2:kind = .prepare;case 3:kind = .status;case 4:kind = .commit;case 5:kind = .cancel;default:return BootCallResult(status:kIOReturnUnsupported,bytes:Data(),actual:0)}
        guard f.kind==kind else{return BootCallResult(status:kIOReturnBadArgument,bytes:Data(),actual:0)}
        var bytes=Data(count:selector==3 ? 192:136),actual=bytes.count
        let status=bytes.withUnsafeMutableBytes{out in input.withUnsafeBytes{source in IOConnectCallStructMethod(connection,selector,source.baseAddress,input.count,out.baseAddress,&actual)}}
        guard status==0,actual>=0,actual<=bytes.count else{return BootCallResult(status:status,bytes:Data(),actual:actual)}
        return BootCallResult(status:status,bytes:Data(bytes.prefix(actual)),actual:actual)
    }
}
// Synchronous resource owner; run on the runner's worker, never the UI queue.
// A timed-out native call still owns its connection until it actually returns.
final class BootControlConnection {
    private let backend:BootControlBackend,policy:BootControlPolicy,lifetime:BootControlLifetime
    private var service:UInt32=0,connection:UInt32=0,next:UInt64=1
    private var expected:BootServiceIdentity?,hello:BootIPCFrame?,lease:PersistentBootLease?,admission:PersistentBootAdmission?,boundary:BootBoundaryReport?
    private let lock=NSLock()
    private let now:()->UInt64
    private var recoveryStore:BootSessionStore?,recoveryClaim:BootRecoveryStoreClaim?,recoveryBudget:BootRecoveryBudget?
    private var recoverySubmitted=false
    private var recoveryPersistenceStarted=false,recoveryDirtyWritten=false,recoveryActivationSubmitted=false
    private var value:BootControlPhase = .connecting
    private let onPhase:(BootControlPhase)->Void
    private let onRecoveryDeadline:(UInt64)->Void,onCloseResult:(Int32)->Void
    private func phase(_ new:BootControlPhase){value=new;onPhase(new)}
    private var closeFault:Int32=0
    var closeError:Int32 {lock.lock();defer{lock.unlock()};return closeFault}
    private var cleanWritten=false,commitSubmitted=false,commitPersistenceStarted=false
    var phase:BootControlPhase {lock.lock();defer{lock.unlock()};return value}
    var durableCleanWritten:Bool {lock.lock();defer{lock.unlock()};return cleanWritten}
    var remoteCommitAttempted:Bool {lock.lock();defer{lock.unlock()};return commitSubmitted}
    var remoteRecoveryReservationAttempted:Bool {lock.lock();defer{lock.unlock()};return recoverySubmitted}
    var recoveryJournalWriteStarted:Bool {lock.lock();defer{lock.unlock()};return recoveryPersistenceStarted}
    var durableRecoveryDirtyWritten:Bool {lock.lock();defer{lock.unlock()};return recoveryDirtyWritten}
    var remoteRecoveryActivationAttempted:Bool {lock.lock();defer{lock.unlock()};return recoveryActivationSubmitted}
    init(service:UInt32,backend:BootControlBackend=IOKitBootControlBackend(),policy:BootControlPolicy = .compiled,lifetime:BootControlLifetime=BootControlLifetime(),now:@escaping()->UInt64={DispatchTime.now().uptimeNanoseconds},onRecoveryDeadline:@escaping(UInt64)->Void={_ in},onCloseResult:@escaping(Int32)->Void={_ in},onPhase:@escaping(BootControlPhase)->Void={_ in}) throws {
        self.backend=backend;self.policy=policy;self.lifetime=lifetime;self.onPhase=onPhase;self.now=now;self.onRecoveryDeadline=onRecoveryDeadline;self.onCloseResult=onCloseResult
        guard policy.enabled,policy.pins.configured,backend.bootCommandsAvailable else{throw BootControlError.disabled}
        onPhase(.connecting);try lifetime.check();guard service != 0 else{throw BootConnectionError.identity}
        try backend.retainService(service);self.service=service
        do {
            try lifetime.check();let identity=try backend.identity(service);try lifetime.check()
            guard policy.pins.accepts(identity) else{throw BootConnectionError.identity};expected=identity
            let opened=backend.open(service);connection=opened.connection;try lifetime.check()
            guard opened.status==0,connection != 0 else{throw BootConnectionError.system("open",opened.status)}
            try checkIdentity();let response=try call(0,Data(),lengths:[136])
            let f=try BootIPCFrame.decode(response)
            guard f.kind == .hello,try f.deviceBinding().registryID==identity.interfaceRegistryID else{throw BootConnectionError.identity}
            hello=f;try checkIdentity();phase(.connected)
        }catch{phase(.failed);invalidate();throw error}
    }
    deinit{invalidate()}
    private func invalidate(){
        if connection != 0{let right=connection;connection=0;let error=backend.close(right);if closeFault==0{closeFault=error};onCloseResult(error)}
        if service != 0{let held=service;service=0;backend.releaseService(held)}
        recoveryBudget=nil;recoveryClaim=nil;recoveryStore=nil // Only after close actually returns.
    }
    private func checkIdentity()throws{
        try lifetime.check();guard connection != 0,let expected=expected else{throw BootConnectionError.closed}
        let current=try backend.identity(service);try lifetime.check()
        guard current==expected,policy.pins.accepts(current) else{throw BootConnectionError.identity}
    }
    private func call(_ selector:UInt32,_ input:Data,lengths:Set<Int>)throws->Data{
        try lifetime.check()
        if selector==8,let budget=recoveryBudget{_ = try budget.remainingNanoseconds(now:now())}
        if selector==4{commitSubmitted=true};if selector==7{recoverySubmitted=true};if selector==8{recoveryActivationSubmitted=true};let result=backend.call(connection,selector:selector,input:input);try lifetime.check()
        guard result.status==0 else{throw BootConnectionError.system("control method",result.status)}
        guard lengths.contains(result.actual),result.bytes.count==result.actual else{throw BootConnectionError.badOutput}
        return result.bytes
    }
    private func advance()throws{guard next>0 else{throw BootIPCError.exhausted};next=next==UInt64.max ? 0:next+1}
    private func failed(){phase(commitPersistenceStarted ? .commitUncertain:recoverySubmitted ? .recoveryUncertain:.failed);invalidate()}
    func reserveRecovery(store:BootSessionStore)throws{
        lock.lock();defer{lock.unlock()}
        guard value == .connected,let hello=hello,next>0 else{throw BootControlError.wrongPhase}
        guard let recovery=backend as? BootRecoveryControlBackend,recovery.recoveryCommandsAvailable else{throw BootControlError.disabled}
        do{
            phase(.recoveryReserving);try checkIdentity()
            let claim=try store.recoveryClaim();recoveryStore=store;recoveryClaim=claim
            var query=hello;query.kind = .status;query.request=next
            let request=try BootRecoveryReserveMessage(query:query,prior:BootRecoveryPriorMessage(claim.priorBytes)).encoded()
            try checkIdentity();try lifetime.check();let sent=now()
            let (end,overflow)=sent.addingReportingOverflow(BootRecoveryReceiptMessage.nominalGrantMicroseconds*1000)
            guard !overflow else{throw BootControlError.invalidDeadline}
            onRecoveryDeadline(end) // Arm the independent watchdog BEFORE RPC7.
            let admissionTime=now()
            guard admissionTime>=sent,admissionTime<end else{throw BootControlError.timeout}
            let response=try call(7,request,lengths:[248])
            try checkIdentity();try store.validateRecoveryClaim(claim)
            let budget=try BootRecoveryBudget(receiptData:response,requestData:request,sentAt:sent,receivedAt:now())
            _ = try budget.remainingNanoseconds(now:now());try lifetime.check()
            recoveryBudget=budget;try advance();phase(.recoveryReserved)
        }catch{failed();throw error}
    }
    func recoveryRemainingNanoseconds()throws->UInt64{
        lock.lock();defer{lock.unlock()}
        guard value == .recoveryReserved,let budget=recoveryBudget,let store=recoveryStore,let claim=recoveryClaim else{throw BootControlError.wrongPhase}
        do{try checkIdentity();try store.validateRecoveryClaim(claim);try lifetime.check();return try budget.remainingNanoseconds(now:now())}
        catch{failed();throw error}
    }
    func activateRecovery()throws{
        lock.lock();defer{lock.unlock()}
        guard value == .recoveryReserved,let budget=recoveryBudget,let store=recoveryStore,let claim=recoveryClaim,let hello=hello,next>0 else{throw BootControlError.wrongPhase}
        guard BootSessionStore.recoveryTransactionsAvailable else{throw BootStoreError.recoveryUnavailable}
        do{
            try checkIdentity();try store.validateRecoveryClaim(claim)
            let permit=BootRecoveryConnectionPermit(store:store,claim:claim,binding:try hello.deviceBinding(),nonce:hello.nonce,deadline:budget.deadlineNanoseconds,now:now,verify:{[unowned self] in
                // Called only from the synchronous store issuer below.
                try self.checkIdentity()
                let time=self.now();_ = try budget.remainingNanoseconds(now:time);return time
            })
            let authorization=try store.authorizeReservedRecovery(permit)
            try lifetime.check();phase(.recoveryPersisting);recoveryPersistenceStarted=true
            let lease=try store.recover(authorization);self.lease=lease;recoveryDirtyWritten=true
            try lifetime.check();_ = try budget.remainingNanoseconds(now:now())
            let admission=try store.admission(for:lease,connectionNonce:hello.nonce);self.admission=admission
            let prepared=try BootPreparedRequest(admission:admission,hello:hello,request:next)
            let activation=try BootRecoveryActivateMessage(prepare:BootIPCFrame.decode(prepared.bytes),ticket:budget.receipt.ticket).encoded()
            try checkIdentity();_ = try budget.remainingNanoseconds(now:now());try lifetime.check();phase(.recoveryActivating)
            let reply=try call(8,activation,lengths:[152]);guard reply==activation else{throw BootIPCError.wrongSession}
            try checkIdentity();_ = try budget.remainingNanoseconds(now:now());try advance();phase(.prepared)
            recoveryBudget=nil;recoveryClaim=nil
        }catch{failed();throw error}
    }
    func begin(store:BootSessionStore)throws{
        lock.lock();defer{lock.unlock()};guard value == .connected,let hello=hello,next>0 else{throw BootControlError.wrongPhase}
        do {
            try checkIdentity();try lifetime.check();let lease=try store.prepare(binding:hello.deviceBinding(),connectionNonce:hello.nonce);self.lease=lease
            try lifetime.check();let admission=try store.admission(for:lease,connectionNonce:hello.nonce);self.admission=admission
            let request=try BootPreparedRequest(admission:admission,hello:hello,request:next)
            let ack=try call(2,request.bytes,lengths:[136]);guard ack==request.bytes else{throw BootIPCError.wrongSession}
            try checkIdentity();try advance();phase(.prepared)
        }catch{failed();throw error}
    }
    @discardableResult func pollBoundary()throws->Bool{
        lock.lock();defer{lock.unlock()};guard (value == .prepared || value == .waiting),let hello=hello,let admission=admission,next>0 else{throw BootControlError.wrongPhase}
        do{
            try checkIdentity();var query=hello;query.kind = .status;query.request=next;let bytes=try query.encoded()
            let reply=try call(3,bytes,lengths:[136,192]);try checkIdentity()
            if reply.count==136 {guard reply==bytes else{throw BootIPCError.wrongSession};try advance();phase(.waiting);return false}
            let message=try BootBoundaryMessage.decode(reply)
            boundary=try message.report(admission:admission,hello:hello,request:next)
            try advance();phase(.boundaryReady);return true
        }catch{failed();throw error}
    }
    func commit(store:BootSessionStore)throws->PersistentBootCommit{
        lock.lock();defer{lock.unlock()};guard value == .boundaryReady,let boundary=boundary,let hello=hello,next>0 else{throw BootControlError.wrongPhase}
        do{
            if let held=recoveryStore,held !== store{throw BootStoreError.wrongLease}
            try checkIdentity();phase(.committing)
            try lifetime.check();commitPersistenceStarted=true;let receipt=try store.commit(boundary);cleanWritten=true;try lifetime.check()
            let request=try BootCommitRequest(receipt:receipt,hello:hello,request:next)
            try checkIdentity();try lifetime.check()
            let reply=try call(4,request.bytes,lengths:[136]);guard reply==request.bytes else{throw BootIPCError.wrongSession}
            try checkIdentity();try advance();phase(.complete);return receipt
        }catch{failed();throw error}
    }
    func cancelRequest()throws{
        lock.lock();defer{lock.unlock()}
        guard [.prepared,.waiting,.boundaryReady].contains(value),let hello=hello,let lease=lease,next>0 else{throw BootControlError.wrongPhase}
        do{
            try checkIdentity();var frame=hello;frame.kind = .cancel;frame.request=next;var id=lease.id.uuid
            frame.lease=withUnsafeBytes(of:&id){Data($0)};frame.generation=lease.generation
            let bytes=try frame.encoded(),reply=try call(5,bytes,lengths:[136]);guard reply==bytes else{throw BootIPCError.wrongSession}
            try checkIdentity();try advance();phase(.cancelRequested);invalidate()
        }catch{failed();throw error}
    }
    func close(){lock.lock();defer{lock.unlock()};if value == .connected{phase(.closed)}else if [.recoveryReserving,.recoveryReserved,.recoveryPersisting,.recoveryActivating].contains(value){phase(.recoveryUncertain)}else if [.prepared,.waiting,.boundaryReady,.committing].contains(value){phase(commitPersistenceStarted ? .commitUncertain:.abandoned)};invalidate()}
}
