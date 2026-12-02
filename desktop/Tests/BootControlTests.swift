import Foundation

@main struct BootControlTests {
 static var checks=0
 static let policy=BootControlPolicy(enabled:true,pins:BootDriverPins(hashes:[Data(repeating:1,count:20)]))
 static func check(_ condition:@autoclosure()->Bool,_ name:String){checks+=1;if !condition(){fatalError(name)}}
 static func rejects(_ name:String,_ body:()throws->Void){do{try body();fatalError("accepted "+name)}catch{checks+=1}}
 static func temporary()throws->URL{let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-control-\(UUID())");try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return root}
 static func wait(_ semaphore:DispatchSemaphore,_ name:String){check(semaphore.wait(timeout:.now()+10) == .success,name)}
 static func retired(_ job:BootControlJob){let limit=DispatchTime.now()+10;while !job.workerRetired && DispatchTime.now()<limit{Thread.sleep(forTimeInterval:0.001)};check(job.workerRetired,"worker really returned")}
 final class Results {
  let lock=NSLock(),ready=DispatchSemaphore(value:0)
  var values:[Result<BootControlSuccess,Error>]=[]
  func add(_ value:Result<BootControlSuccess,Error>){lock.lock();values.append(value);lock.unlock();ready.signal()}
  var count:Int{lock.lock();defer{lock.unlock()};return values.count}
  func first()->Result<BootControlSuccess,Error>{lock.lock();defer{lock.unlock()};return values[0]}
 }
 static func main()throws{
  let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
  let backend=try ControlTestBackend(root:root),store=try BootSessionStore(directory:root)
  rejects("production disabled before IOKit"){_ = try BootControlConnection(service:1,backend:backend)}
  check(backend.callList.isEmpty&&controlPhase(root)==nil,"disabled means no reservation or calls")
  let native=IOKitBootControlBackend();check(!native.bootCommandsAvailable&&native.call(0,selector:2,input:Data()).status != 0,"production control backend gated")
  for timeout in [0.0,-1.0,Double.infinity,Double.nan,601.0] {
   rejects("invalid deadline"){_ = try BootControlRunner().start(service:1,store:store,backend:backend,policy:policy,timeout:timeout,callbackQueue:.global(),completion:{_ in})}
  }
  let timerSignal=DispatchSemaphore(value:0),timerClock=SystemBootDeadlines.shared,deadline=DispatchTime.now().uptimeNanoseconds+20_000_000
  let timer=timerClock.schedule(at:deadline){assert(timerClock.now>=deadline);timerSignal.signal()}
  wait(timerSignal,"system deadline timer fired on its own queue");timer.cancel()
  let expired=BootControlLifetime();expired.arm(DispatchTime.now().uptimeNanoseconds)
  rejects("wall clock deadline checked without waiting for timer delivery"){try expired.check()}
  let c=try BootControlConnection(service:1,backend:backend,policy:policy)
  rejects("commit before boundary"){_ = try c.commit(store:store)}
  try c.begin(store:store);rejects("begin once"){try c.begin(store:store)}
  backend.pendingPolls=2;check(try! c.pollBoundary()==false,"first pending echo");check(try! c.pollBoundary()==false,"second pending echo");check(try! c.pollBoundary(),"verified boundary")
  let receipt=try c.commit(store:store);check(receipt.available==254&&c.phase == .complete&&c.durableCleanWritten&&c.remoteCommitAttempted,"commit complete only after durable CLEAN and exact ACK")
  check(backend.callList==[0,2,3,3,3,4],"polling never repeats OUT commands")
  rejects("duplicate commit"){_ = try c.commit(store:store)};c.close();c.close();check(backend.closeCount==1&&backend.releaseCount==1,"resource close exactly once")
  for mode in 0..<4 {
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir),x=try BootControlConnection(service:1,backend:b,policy:policy)
   if mode==0{b.failSelector=2};if mode==1{b.corruptSelector=2}
   if mode<2{rejects("prepare failure"){try x.begin(store:s)}}
   else{try x.begin(store:s);if mode==2{b.invalidBoundary=true}else{b.changedAt=6};rejects("boundary/identity failure"){_ = try x.pollBoundary()}}
   check(x.phase == .failed&&controlPhase(dir)=="DIRTY" && !b.callList.contains(4),"failed precommit remains DIRTY")
   let before=b.callList;rejects("no retry after failure"){try x.begin(store:s)};check(before==b.callList&&b.closeCount==1,"no automatic resubmission")
  }
  for corrupt in [false,true] {
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir),x=try BootControlConnection(service:1,backend:b,policy:policy)
   try x.begin(store:s);check(try! x.pollBoundary(),"ready for uncertain commit")
   if corrupt{b.corruptSelector=4}else{b.failSelector=4}
   rejects("unconfirmed commit"){_ = try x.commit(store:s)}
   check(x.phase == .commitUncertain&&x.durableCleanWritten&&x.remoteCommitAttempted&&b.committed&&controlPhase(dir)=="CLEAN","lost commit ACK never rolls back or claims success")
   let before=b.callList;rejects("uncertain commit is not replayed"){_ = try x.commit(store:s)};check(before==b.callList,"no second commit")
  }
  do{
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   enum Fault:Error{case sync}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir,checkpoint:{if $0=="archive.afterWrite"{throw Fault.sync}}),x=try BootControlConnection(service:1,backend:b,policy:policy)
   try x.begin(store:s);_ = try x.pollBoundary();rejects("persistence error"){_ = try x.commit(store:s)}
   check(x.phase == .commitUncertain && !x.durableCleanWritten && !x.remoteCommitAttempted && !b.callList.contains(4),"no native commit after a failed fsync transaction")
  }
  do{
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir),x=try BootControlConnection(service:1,backend:b,policy:policy)
   try x.begin(store:s);try x.cancelRequest();check(x.phase == .cancelRequested&&controlPhase(dir)=="DIRTY"&&b.callList==[0,2,5],"cancel ACK is not restoration or CLEAN")
  }
  // Complete asynchronous transaction through the C++ owner with actual disk synchronizations.
  do{
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlPipeBackend(root:dir),s=try BootSessionStore(directory:dir),runner=BootControlRunner(),results=Results()
   let job=try runner.start(service:1,store:s,backend:b,policy:policy,timeout:10,pollInterval:0.01,callbackQueue:.global(),completion:results.add)
   wait(results.ready,"cross-language runner completed");retired(job)
   switch results.first(){case .success(let success):check(success.receipt.available==254&&controlPhase(dir)=="CLEAN"&&b.model.closeCount==0,"committed session retains connection for handoff");success.close();success.close();wait(b.model.closed,"success resources closed asynchronously");let limit=DispatchTime.now()+10;while success.closeResult==nil && DispatchTime.now()<limit{Thread.sleep(forTimeInterval:0.001)};check(success.closeResult==0&&b.model.releaseCount==1,"handoff resources retired exactly once")
   case .failure(let error):fatalError("cross-language runner failed: \(error)")}
   check(results.count==1&&b.model.closeCount==1,"success published and retired once")
  }
  do{
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir),runner=BootControlRunner(),results=Results(),clock=TestBootDeadlines();clock.expireOnSchedule=true
   let job=try runner.start(service:1,store:s,backend:b,policy:policy,timeout:1,callbackQueue:.global(),scheduler:clock,completion:results.add)
   wait(results.ready,"deadline before worker admission");retired(job)
   check(b.callList.isEmpty&&controlPhase(dir)==nil&&b.closeCount==0&&results.count==1,"expired job cannot open or reserve a lease")
  }
  // Delayed open/prepare/commit replies: timeout reports promptly, resources stay owned.
  for stage in [0,2,4] {
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir),runner=BootControlRunner(),results=Results()
   if stage==0{b.blockOpen=true}else{b.blockSelector=UInt32(stage);b.blockAfterEffect=true}
   let clock=TestBootDeadlines()
   let job=try runner.start(service:1,store:s,backend:b,policy:policy,timeout:1,pollInterval:0.01,callbackQueue:.global(),scheduler:clock,completion:results.add)
   wait(b.entered,"native call blocked");clock.expire();wait(results.ready,"timeout published without waiting for native call")
   switch results.first(){case .failure(let error):guard case BootControlError.timeout=error else{fatalError("wrong timeout error \(error)")};case .success:fatalError("timed out call succeeded")}
   check(job.awaitingRetirement&&b.closeCount==0&&b.releaseCount==0,"no forced close/free while call pending")
   rejects("runner cannot overlap quarantined job"){_ = try runner.start(service:1,store:s,backend:b,policy:policy,timeout:1,callbackQueue:.global(),completion:results.add)}
   let calls=b.callList;b.allow.signal();retired(job)
   check(results.count==1&&b.callList==calls&&b.closeCount==1&&b.releaseCount==1,"late response cannot advance or replace timeout")
   check(controlPhase(dir)==(stage==0 ? nil:stage==2 ? "DIRTY":"CLEAN"),"durable state preserved after timeout")
   if stage==4{check(job.lastPhase == .commitUncertain,"commit timeout has an explicit uncertain state")}
  }
  do{
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let b=try ControlTestBackend(root:dir),s=try BootSessionStore(directory:dir),runner=BootControlRunner(),results=Results()
   b.blockSelector=2;b.blockAfterEffect=true;b.blockClose=true;b.closeStatus = -7
   let job=try runner.start(service:1,store:s,backend:b,policy:policy,timeout:5,callbackQueue:.global(),completion:results.add)
   wait(b.entered,"prepare pending before user cancel");job.cancel();job.cancel();wait(results.ready,"cancel published")
   b.allow.signal();wait(b.closeEntered,"native close pending")
   check(!job.workerRetired&&b.releaseCount==0,"retain service until close actually returns")
   b.allowClose.signal();retired(job)
   check(job.closeError == -7&&results.count==1&&b.closeCount==1&&b.callList==[0,2],"cancel is one-shot and no request follows late prepare")
  }
  // Deadline during the second state write (CLEAN): no commit RPC may follow its late fsync.
  do{
   let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
   let gate=DispatchSemaphore(value:0),entered=DispatchSemaphore(value:0);var writes=0
   let s=try BootSessionStore(directory:dir,checkpoint:{point in if point=="state.afterDirectorySync"{writes+=1;if writes==2{entered.signal();gate.wait()}}})
   let b=try ControlTestBackend(root:dir),runner=BootControlRunner(),results=Results()
   let clock=TestBootDeadlines()
   let job=try runner.start(service:1,store:s,backend:b,policy:policy,timeout:1,pollInterval:0.01,callbackQueue:.global(),scheduler:clock,completion:results.add)
   wait(entered,"CLEAN synchronization pending");clock.expire();wait(results.ready,"deadline does not block on fsync")
   check(job.lastPhase == .committing && !b.callList.contains(4),"late sync has not admitted commit")
   gate.signal();retired(job);check(job.lastPhase == .commitUncertain&&controlPhase(dir)=="CLEAN" && !b.callList.contains(4)&&results.count==1,"no commit after timeout during fsync")
  }
  print("Boot control: \(checks) checks; durable protocol flow, C++ integration, pending replies, exact ACKs, no retry, cancellation/deadline quarantine and late fsync passed")
 }
}
