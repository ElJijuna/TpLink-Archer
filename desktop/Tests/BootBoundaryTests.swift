import Foundation
import CryptoKit
@main struct BootBoundaryTests {
 static var checks=0
 static func check(_ value:@autoclosure()->Bool,_ text:String){checks+=1;if !value(){fatalError(text)}}
 static func rejects(_ text:String,_ action:() throws ->Void){do{try action();fatalError("accepted "+text)}catch{checks+=1}}
 static func main() throws {
  let raw=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-boundary-stage203.bin")),golden=try BootBoundaryMessage.decode(raw)
  check(golden.identity.request==3&&golden.identity.generation==17&&golden.quiet==300000&&golden.ageAtAcceptance==3&&golden.discarded==5,"independent 192-byte fixture")
  rejects("boundary is not a command"){_ = try BootIPCFrame.decode(raw)}
  for size in 0..<192{rejects("truncation \(size)"){_ = try BootBoundaryMessage.decode(Data(raw.prefix(size)))}}
  for at in [0,8,10,12,136,140,144,156,160,164,172]{var bad=raw;bad[at]^=0x80;rejects("invalid boundary field \(at)"){_ = try BootBoundaryMessage.decode(bad)}}
  let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-boot-flow-\(UUID())")
  try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? FileManager.default.removeItem(at:root)}
  let helloBytes=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-ipc-stage201.bin")).prefix(136)
  let hello=try BootIPCFrame.decode(Data(helloBytes)),store=try BootSessionStore(directory:root)
  let lease=try store.prepare(binding:hello.deviceBinding(),connectionNonce:hello.nonce)
  let admission=try store.admission(for:lease,connectionNonce:hello.nonce)
  let prepared=try BootPreparedRequest(admission:admission,hello:hello,request:1)
  let child=Process(),input=Pipe(),output=Pipe()
  child.executableURL=URL(fileURLWithPath:"build/driverkit/driver-boot-owner-test");child.arguments=["--pipe-harness"];child.standardInput=input;child.standardOutput=output
  try child.run();defer{if child.isRunning{child.terminate()}}
  try input.fileHandleForWriting.write(contentsOf:prepared.bytes)
  let reportBytes=output.fileHandleForReading.readData(ofLength:192)
  let boundary=try BootBoundaryMessage.decode(reportBytes)
  check(boundary.identity.digest==admission.recordDigest,"native report bound to exact DIRTY bytes")
  for mode in 0..<4 {
   var wrong=hello;if mode==0{wrong.nonce[0]^=1};if mode==1{wrong.instance[0]^=1};if mode==2{wrong.registry+=1}
   rejects("foreign boundary session \(mode)"){_ = try boundary.report(admission:admission,hello:wrong,request:mode==3 ? 3:2)}
  }
  var changed=reportBytes;changed[72]^=1
  let foreign=try BootBoundaryMessage.decode(changed)
  rejects("foreign lease in boundary"){_ = try foreign.report(admission:admission,hello:hello,request:2)}
  let report=try boundary.report(admission:admission,hello:hello,request:2)
  check(report.firmwareFrames==212&&report.bbWrites==174&&report.windowsRestored&&report.h2cSubmissions==0,"C++ full boot facts decoded by Swift")
  let receipt=try store.commit(report)
  let clean=try Data(contentsOf:root.appendingPathComponent("boot-session.json"))
  var foreignHello=hello;foreignHello.nonce[0]^=1
  rejects("CLEAN receipt cannot migrate connection"){_ = try BootCommitRequest(receipt:receipt,hello:foreignHello,request:3)}
  let commit=try BootCommitRequest(receipt:receipt,hello:hello,request:3)
  let frame=try BootIPCFrame.decode(commit.bytes)
  check(frame.generation==lease.generation+1&&frame.digest==Data(SHA256.hash(data:clean))&&frame.digest != admission.recordDigest,"CLEAN receipt follows durable commit, not DIRTY hash")
  rejects("commit envelope cannot be constructed twice"){_ = try BootCommitRequest(receipt:receipt,hello:hello,request:4)}
  try input.fileHandleForWriting.write(contentsOf:commit.bytes);try input.fileHandleForWriting.close()
  let ack=output.fileHandleForReading.readData(ofLength:136);check(ack==commit.bytes,"native owner commits exactly the durable host receipt")
  child.waitUntilExit();check(child.terminationStatus==0,"C++ owner rejects duplicate commit without further bus activity")
  rejects("store commit cannot replay"){_ = try store.commit(report)}
  print("Boot boundary Swift: \(checks) checks; independent fixture and real host fsync → C++ simulated boot → verified report → durable CLEAN → native commit round trip passed")
 }
}
