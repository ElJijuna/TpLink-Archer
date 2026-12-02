import Foundation
import CryptoKit
func controlRecord(_ root:URL)throws->Data {try Data(contentsOf:root.appendingPathComponent("boot-session.json"))}
func controlPhase(_ root:URL)->String? {
 guard let bytes=try? controlRecord(root),let envelope=try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],let text=envelope["payload"] as? String,let payload=Data(base64Encoded:text),let record=try? JSONSerialization.jsonObject(with:payload) as? [String:Any] else{return nil}
 return record["phase"] as? String
}
final class ControlTestBackend:BootControlBackend {
 let root:URL
 let mutex=NSLock()
 var bootCommandsAvailable=true
 var hello:BootIPCFrame
 private var calls:[UInt32]=[],opens=0,closes=0,releases=0,snapshots=0,next:UInt64=1,prepared:BootIPCFrame?
 private var didCommit=false
 var pendingPolls=0,failSelector:UInt32?,corruptSelector:UInt32?,invalidBoundary=false,changedAt=0,closeStatus:Int32=0
 var blockSelector:UInt32?,blockAfterEffect=false,blockOpen=false,blockClose=false
 var onCall:((UInt32)->Void)?
 let entered=DispatchSemaphore(value:0),allow=DispatchSemaphore(value:0),closeEntered=DispatchSemaphore(value:0),allowClose=DispatchSemaphore(value:0),closed=DispatchSemaphore(value:0)
 init(root:URL)throws {self.root=root;let all=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-ipc-stage201.bin"));hello=try BootIPCFrame.decode(Data(all.prefix(136)))}
 var callList:[UInt32]{mutex.lock();defer{mutex.unlock()};return calls}
 var closeCount:Int{mutex.lock();defer{mutex.unlock()};return closes}
 var releaseCount:Int{mutex.lock();defer{mutex.unlock()};return releases}
 var committed:Bool{mutex.lock();defer{mutex.unlock()};return didCommit}
 func retainService(_ service:UInt32)throws{}
 func releaseService(_ service:UInt32){mutex.lock();releases+=1;mutex.unlock()}
 func identity(_ service:UInt32)throws->BootServiceIdentity {
  mutex.lock();snapshots+=1;let changed=snapshots==changedAt;mutex.unlock()
  return BootServiceIdentity(serviceRegistryID:changed ? 9:8,interfaceRegistryID:hello.registry,userClass:"ArcherUSB",serverName:"local.archer.control.driver",codeHash:Data(repeating:1,count:20),networkService:true,usbInterface:true)
 }
 func open(_ service:UInt32)->BootOpenResult{mutex.lock();opens+=1;mutex.unlock();if blockOpen{entered.signal();allow.wait()};return BootOpenResult(status:0,connection:2)}
 func close(_ connection:UInt32)->Int32{mutex.lock();closes+=1;mutex.unlock();closeEntered.signal();if blockClose{allowClose.wait()};closed.signal();return closeStatus}
 func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
  mutex.lock();calls.append(selector);mutex.unlock()
  if blockSelector==selector && !blockAfterEffect{entered.signal();allow.wait()}
  onCall?(selector)
  var output=Data()
  do {
   if selector==0{output=try hello.encoded()}
   else{
    let f=try BootIPCFrame.decode(input);assert(f.request==next&&f.registry==hello.registry&&f.epoch==hello.epoch&&f.instance==hello.instance&&f.nonce==hello.nonce);next+=1
    switch selector {
    case 2:
     assert(f.kind == .prepare&&prepared==nil&&controlPhase(root)=="DIRTY")
     let persisted=try controlRecord(root);assert(f.digest==Data(SHA256.hash(data:persisted)));prepared=f;output=input
    case 3:
     assert(f.kind == .status);guard let prepared=prepared else{fatalError("query before prepare")}
     if pendingPolls>0{pendingPolls-=1;output=input}
     else{
      var header=prepared;header.request=f.request;output=try header.encoded();output[10]=6;output[12]=192
      let fixture=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-boundary-stage203.bin"));output.append(fixture[136..<192])
      if invalidBoundary{output[156]=1}
     }
    case 4:
     guard let prepared=prepared else{fatalError("commit before prepare")}
     assert(f.kind == .commit&&f.generation==prepared.generation+1&&f.lease==prepared.lease&&controlPhase(root)=="CLEAN")
     let persisted=try controlRecord(root);assert(f.digest==Data(SHA256.hash(data:persisted)))
     mutex.lock();assert(!didCommit);didCommit=true;mutex.unlock();output=input
    case 5:assert(f.kind == .cancel&&f.generation==prepared!.generation);output=input
    default:fatalError("unexpected selector")
    }
   }
  }catch{fatalError("invalid test transport: \(error)")}
  if blockSelector==selector && blockAfterEffect{entered.signal();allow.wait()}
  if corruptSelector==selector{output[56]^=1}
  return BootCallResult(status:failSelector==selector ? -1:0,bytes:output,actual:output.count)
 }
}
final class ControlPipeBackend:BootControlBackend {
 let model:ControlTestBackend
 var bootCommandsAvailable:Bool{true}
 private var child:Process?,input:Pipe?,output:Pipe?,committed=false
 init(root:URL)throws{model=try ControlTestBackend(root:root)}
 func retainService(_ service:UInt32)throws{try model.retainService(service)}
 func releaseService(_ service:UInt32){model.releaseService(service)}
 func identity(_ service:UInt32)throws->BootServiceIdentity{try model.identity(service)}
 func open(_ service:UInt32)->BootOpenResult{model.open(service)}
 func call(_ connection:UInt32,selector:UInt32,input bytes:Data)->BootCallResult {
  do{
   if selector==0{return model.call(connection,selector:0,input:bytes)}
   if selector==2{
    assert(controlPhase(model.root)=="DIRTY");let f=try BootIPCFrame.decode(bytes);let persisted=try controlRecord(model.root);assert(f.digest==Data(SHA256.hash(data:persisted)))
    let p=Process(),i=Pipe(),o=Pipe();p.executableURL=URL(fileURLWithPath:"build/driverkit/driver-boot-owner-test");p.arguments=["--pipe-harness"];p.standardInput=i;p.standardOutput=o;child=p;input=i;output=o
    try p.run();try i.fileHandleForWriting.write(contentsOf:bytes);return BootCallResult(status:0,bytes:bytes,actual:136)
   }
   if selector==3{
    let reply=output!.fileHandleForReading.readData(ofLength:192);let report=try BootBoundaryMessage.decode(reply),query=try BootIPCFrame.decode(bytes);assert(query.request==report.identity.request)
    return BootCallResult(status:0,bytes:reply,actual:reply.count)
   }
   if selector==4{
    assert(controlPhase(model.root)=="CLEAN");try input!.fileHandleForWriting.write(contentsOf:bytes);try input!.fileHandleForWriting.close()
    let ack=output!.fileHandleForReading.readData(ofLength:136);child!.waitUntilExit();assert(child!.terminationStatus==0);committed=true
    return BootCallResult(status:0,bytes:ack,actual:ack.count)
   }
   fatalError("unsupported pipe command")
  }catch{fatalError("pipe backend: \(error)")}
 }
 func close(_ connection:UInt32)->Int32{
  if let child=child,child.isRunning{if !committed{child.terminate()};child.waitUntilExit()}
  return model.close(connection)
 }
}

final class TestBootDeadlines:BootDeadlineScheduler {
 private struct Item {let at:UInt64;let action:()->Void}
 var expireOnSchedule=false
 private let lock=NSLock();private var time:UInt64=1,next:UInt64=1,items:[UInt64:Item]=[:]
 var now:UInt64 {lock.lock();defer{lock.unlock()};return time}
 private final class Token:BootDeadlineToken {
  let cancelAction:()->Void;init(_ body:@escaping()->Void){cancelAction=body};func cancel(){cancelAction()}
 }
 func schedule(at:UInt64,_ action:@escaping()->Void)->BootDeadlineToken {
  lock.lock();let id=next;next+=1;items[id]=Item(at:at,action:action);if expireOnSchedule{time=at};let expired=at<=time;if expired{items[id]=nil};lock.unlock()
  if expired{action()}
  return Token{[weak self] in guard let self=self else{return};self.lock.lock();self.items[id]=nil;self.lock.unlock()}
 }
 func expire(){lock.lock();time+=10_000_000_000;let ready=items.values.filter{$0.at<=time}.map{$0.action};items=items.filter{$0.value.at>time};lock.unlock();for callback in ready{callback()}}
}
