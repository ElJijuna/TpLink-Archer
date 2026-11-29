#include "archer/driver_boot_ipc.hpp"
#include "../driverkit/ArcherUSB/ClientIdentity.hpp"
#include <cassert>
#include <fstream>
#include <iostream>
#include <vector>
using namespace archer;
int main(){
 std::ifstream file("tests/fixtures/boot-ipc-stage201.bin",std::ios::binary);
 std::vector<std::uint8_t> golden((std::istreambuf_iterator<char>(file)),{});assert(golden.size()==136*5);
 std::array<BootIPCFrame,5> frames{};
 for(unsigned i=0;i<5;++i){
  auto& f=frames[i];assert(decode_boot_ipc(golden.data()+i*136,136,f));
  assert(f.registry==0x123456789abcdef0&&f.epoch==0xfedcba9876543210&&unsigned(f.kind)==i+1);
  std::array<std::uint8_t,136> bytes{};assert(encode_boot_ipc(f,bytes.data(),bytes.size()));
  for(unsigned j=0;j<136;++j)assert(bytes[j]==golden[i*136+j]);
 }
 auto unchanged=frames[0];unchanged.registry=999;
 for(unsigned size=0;size<136;++size){auto result=unchanged;assert(!decode_boot_ipc(golden.data(),size,result)&&result.registry==999);}
 auto oversized=golden;assert(!decode_boot_ipc(oversized.data(),137,unchanged));
 for(unsigned index:{0u,7u,8u,10u,12u}){auto corrupt=golden;corrupt[index]^=0x80;assert(!decode_boot_ipc(corrupt.data(),136,unchanged));}
 auto bad=frames[0];bad.nonce={};std::array<std::uint8_t,136> output{};output.fill(0x7f);
 assert(!encode_boot_ipc(bad,output.data(),output.size()));for(auto v:output)assert(v==0x7f);
 BootIPCMetadataSession denied;assert(!denied.open(frames[0],false));BootIPCFrame reply;assert(!denied.status(frames[1],reply));
 BootIPCMetadataSession session;assert(session.open(frames[0],true));assert(!session.open(frames[0],true));
 auto request=frames[1];
 for(unsigned field=0;field<5;++field){auto foreign=request;switch(field){case 0:++foreign.registry;break;case 1:++foreign.epoch;break;case 2:++foreign.instance[0];break;case 3:++foreign.nonce[0];break;default:++foreign.request;break;}assert(!session.status(foreign,reply));}
 assert(session.status(request,reply)&&reply.request==1);assert(!session.status(request,reply));
 ++request.request;assert(session.status(request,reply));assert(!session.status(frames[2],reply));
 session.close();assert(!session.hello(reply)&&!session.status(request,reply)&&!session.open(frames[0],true));
 assert(!archer_client_policy.configured()&&!archer_client_policy.allows({"ABCDE12345","ABCDE12345.local.archer.control",true}));
 BootClientPolicy policy{"ABCDE12345","OTHERPREFIX.local.archer.control"};assert(policy.configured());
 assert(policy.allows({"ABCDE12345","OTHERPREFIX.local.archer.control",true}));
 assert(!policy.allows({"ABCDE12344","OTHERPREFIX.local.archer.control",true}));assert(!policy.allows({"ABCDE12345","OTHERPREFIX.local.archer.control",false}));
 assert(!policy.allows({"ABCDE12345","ABCDE12345.local.archer.control",true}));assert(!policy.allows({nullptr,nullptr,true}));
 for(auto team:{"","abcde12345","ABCDE1234","ABCDE123456"})assert(!(BootClientPolicy{team,"PREFIX.local.archer.control"}.configured()));
 assert(!(BootClientPolicy{"ABCDE12345","PREFIX.*"}.configured()));
 // Preserve valid headers while mutating payloads, so fuzzing reaches all fields.
 unsigned accepted=0,rejected=0;std::uint32_t random=1;
 for(unsigned i=0;i<10000;++i){
  std::array<std::uint8_t,136> bytes{};for(unsigned j=0;j<136;++j)bytes[j]=golden[(i%5)*136+j];
  for(unsigned j=0;j<1+i%16;++j){random=random*1664525+1013904223;const auto at=16+random%120;random=random*1664525+1013904223;bytes[at]^=std::uint8_t(random>>24);}
  BootIPCFrame f;
  if(decode_boot_ipc(bytes.data(),bytes.size(),f)){
   ++accepted;std::array<std::uint8_t,136> encoded{};assert(encode_boot_ipc(f,encoded.data(),encoded.size())&&bytes==encoded);
   BootIPCMetadataSession guard;assert(guard.open(frames[0],true));BootIPCFrame result;
   const bool expected=f.kind==BootIPCKind::status&&f.request==1&&f.registry==frames[1].registry&&f.epoch==frames[1].epoch&&f.instance==frames[1].instance&&f.nonce==frames[1].nonce;
   assert(guard.status(f,result)==expected);
  }else ++rejected;
 }
 assert(accepted&&rejected);assert(!decode_boot_ipc(nullptr,136,unchanged));
 std::cout<<"Boot IPC: five independent wire vectors, 136 truncations, 10000 payload mutations ("<<accepted<<" valid / "<<rejected<<" rejected), identity/nonce/counter/replay and default-deny policy passed\n";

}
