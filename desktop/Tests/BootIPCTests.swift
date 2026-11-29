import Foundation
@main struct BootIPCTests {
 static var checks=0
 static func check(_ value:@autoclosure()->Bool,_ text:String){checks+=1;if !value(){fatalError(text)}}
 static func rejects(_ text:String,_ action:() throws ->Void){do{try action();fatalError("accepted "+text)}catch{checks+=1}}
 static func main() throws {
  let bytes=try Data(contentsOf:URL(fileURLWithPath:"tests/fixtures/boot-ipc-stage201.bin"));check(bytes.count==680,"fixture size")
  var frames:[BootIPCFrame]=[]
  for i in 0..<5 {let raw=Data(bytes[i*136..<(i+1)*136]);let f=try BootIPCFrame.decode(raw);check(try! f.encoded()==raw,"independent golden vector");frames.append(f)}
  for size in 0..<136 {rejects("truncated \(size)"){_ = try BootIPCFrame.decode(Data(bytes.prefix(size)))}}
  rejects("oversized"){_ = try BootIPCFrame.decode(Data(bytes.prefix(137)))}
  for index in [0,7,8,10,12] {var bad=Data(bytes.prefix(136));bad[index]^=0x80;rejects("header \(index)"){_ = try BootIPCFrame.decode(bad)}}
  let peer=try BootMetadataPeer(helloBytes:Data(bytes.prefix(136)))
  let request=try peer.statusRequest();check(request==Data(bytes[136..<272]),"Swift status agrees with C++ fixture")
  rejects("one outstanding request"){_ = try peer.statusRequest()}
  for index in [24,32,40,56] {var bad=request;bad[index]^=1;rejects("foreign response \(index)"){try peer.acceptStatus(bad)}}
  try peer.acceptStatus(request);rejects("duplicate reply"){try peer.acceptStatus(request)}
  let next=try BootIPCFrame.decode(peer.statusRequest());check(next.request==2,"monotonic counter")
  let binding=try peer.hello.deviceBinding()
  check(binding.registryID==0x123456789abcdef0&&binding.transportEpoch==0xfedcba9876543210,"binding preserves 64-bit values")
  check(binding.serviceInstance.uuidString=="01020304-0506-0708-090A-0B0C0D0E0F10","UUID byte order")
  var bad=frames[0];bad.nonce=Data(repeating:0,count:16);rejects("zero nonce"){_ = try bad.encoded()}
  bad.instance=Data();rejects("constructed short UUID cannot bind"){_ = try bad.deviceBinding()}
  print("Boot IPC Swift: \(checks) checks; cross-language vectors, bounds, binding and replay rejection passed")
 }
}
