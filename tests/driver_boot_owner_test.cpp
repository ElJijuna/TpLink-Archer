#include "driver_boot_owner_fixture.hpp"
#include "../driverkit/ArcherUSB/ClientIdentity.hpp"
#include <fstream>
#include <iostream>
using namespace archer;
static std::vector<std::uint8_t> read(const char* path){std::ifstream in(path,std::ios::binary);return {(std::istreambuf_iterator<char>(in)),{}};}
int main(int argc,char**){
 auto fixture=read("tests/fixtures/boot-ipc-stage201.bin");assert(fixture.size()==680);
 BootIPCFrame hello;assert(decode_boot_ipc(fixture.data(),136,hello));
 if(argc==2){
  // Pipe harness: real host persistence + wire codecs, simulated radio/USB only.
  std::array<std::uint8_t,136> request_bytes{};std::cin.read(reinterpret_cast<char*>(request_bytes.data()),136);assert(std::cin.gcount()==136);
  BootIPCFrame prepare;assert(decode_boot_ipc(request_bytes.data(),136,prepare));DriverBootOwner owner;BootIPCMetadataSession channel;assert(channel.open(hello,true)&&channel.accept(prepare));assert(owner.claim(prepare,hello));
  OwnerBootRun run;run.start(hello.epoch);run.ready();DriverBootBoundaryFacts facts;assert(run.sequence.boundary(facts));
  auto query=hello;query.kind=BootIPCKind::status;query.request=prepare.request+1;BootBoundaryIPC report;assert(channel.accept(query));assert(owner.boundary(query,facts,report));
  std::array<std::uint8_t,192> wire{};assert(encode_boot_boundary(report,wire.data(),wire.size()));std::cout.write(reinterpret_cast<const char*>(wire.data()),wire.size());std::cout.flush();
  std::cin.read(reinterpret_cast<char*>(request_bytes.data()),136);assert(std::cin.gcount()==136);BootIPCFrame commit;assert(decode_boot_ipc(request_bytes.data(),136,commit));
  const auto trace=run.bus.trace;assert(channel.accept(commit)&&!channel.accept(commit));assert(owner.commit(commit,run.sequence)&&run.sequence.success());assert(!owner.commit(commit,run.sequence)&&run.bus.trace==trace);
  std::cout.write(reinterpret_cast<const char*>(request_bytes.data()),136);std::cout.flush();return 0;
 }
 assert(!archer_boot_commands_enabled);DriverBootOwner owner;auto prepare=hello;prepare.kind=BootIPCKind::prepare;prepare.request=1;prepare.lease.fill(3);prepare.generation=17;prepare.digest.fill(4);
 for(unsigned i=0;i<6;++i){auto foreign=prepare;switch(i){case 0:++foreign.registry;break;case 1:++foreign.epoch;break;case 2:++foreign.instance[0];break;case 3:++foreign.nonce[0];break;case 4:foreign.generation=~std::uint64_t(0);break;default:foreign.digest={};break;}assert(!owner.claim(foreign,hello)&&owner.phase()==BootOwnerPhase::idle);}
 assert(owner.allows_boot_io(false));assert(owner.claim(prepare,hello));assert(!owner.allows_boot_io(false)&&owner.allows_boot_io(true));assert(!owner.claim(prepare,hello));
 OwnerBootRun run;run.start(hello.epoch);DriverBootBoundaryFacts unchanged;unchanged.firmware_frames=777;assert(!run.sequence.boundary(unchanged)&&unchanged.firmware_frames==777);
 auto commit=prepare;commit.kind=BootIPCKind::commit;commit.request=3;commit.generation=18;commit.digest.fill(5);commit.reserved=2;commit.available=254;
 assert(!owner.commit(commit,run.sequence));
 DriverBootOwner early;assert(early.claim(prepare,hello));OwnerBootRun not_ready;not_ready.start(hello.epoch);
 DriverBootBoundaryFacts synthetic{true,true,212,174,0xc000022,0x300007,{hello.epoch,300000,0,0,0,false,false},3};
 auto early_query=hello;early_query.kind=BootIPCKind::status;early_query.request=2;BootBoundaryIPC early_report;
 assert(early.boundary(early_query,synthetic,early_report));assert(!early.commit(commit,not_ready.sequence)&&!not_ready.sequence.success());
 run.ready();DriverBootBoundaryFacts facts;assert(run.sequence.boundary(facts));assert(facts.cold_verified&&facts.windows_restored&&facts.firmware_frames==212&&facts.bb_writes==174&&facts.drain.quiet_us==300000&&facts.quiet_age_at_accept_us==3);
 auto query=hello;query.kind=BootIPCKind::status;query.request=2;BootBoundaryIPC report;
 for(unsigned i=0;i<5;++i){auto wrong=facts;switch(i){case 0:wrong.cold_verified=false;break;case 1:wrong.windows_restored=false;break;case 2:wrong.drain.active_requests=1;break;case 3:wrong.quiet_age_at_accept_us=10001;break;default:wrong.firmware_frames=211;break;}assert(!owner.boundary(query,wrong,report));}
 assert(owner.boundary(query,facts,report));assert(!owner.boundary(query,facts,report));
 for(unsigned i=0;i<8;++i){auto bad=commit;switch(i){case 0:++bad.nonce[0];break;case 1:++bad.lease[0];break;case 2:--bad.generation;break;case 3:++bad.generation;break;case 4:bad.digest=prepare.digest;break;case 5:bad.request=2;break;case 6:bad.available=253;break;default:++bad.epoch;break;}assert(!owner.commit(bad,run.sequence)&&!run.sequence.success());}
 assert(owner.commit(commit,run.sequence)&&run.sequence.success());assert(!owner.commit(commit,run.sequence));assert(!owner.drop(hello.nonce.data(),16)&&!owner.allows_boot_io(false)&&owner.allows_boot_io(true));
 DriverBootOwner dropped;assert(dropped.claim(prepare,hello));auto foreign=hello.nonce;++foreign[0];assert(!dropped.drop(foreign.data(),16));assert(dropped.drop(hello.nonce.data(),16)&&!dropped.allows_boot_io(false));assert(!dropped.claim(prepare,hello));
 DriverBootOwner cancelled;assert(cancelled.claim(prepare,hello));auto cancel=prepare;cancel.kind=BootIPCKind::cancel;cancel.request=2;cancel.digest={};assert(cancelled.cancel(cancel));assert(!cancelled.cancel(cancel)&&!cancelled.claim(prepare,hello));
 const auto golden=read("tests/fixtures/boot-boundary-stage203.bin");assert(golden.size()==192);BootBoundaryIPC decoded;assert(decode_boot_boundary(golden.data(),golden.size(),decoded));std::array<std::uint8_t,192> out{};assert(encode_boot_boundary(decoded,out.data(),out.size()));for(unsigned i=0;i<192;++i)assert(out[i]==golden[i]);
 for(unsigned size=0;size<192;++size)assert(!decode_boot_boundary(golden.data(),size,decoded));
 for(unsigned at:{0u,8u,10u,12u,136u,140u,144u,148u,152u,156u,160u,164u,168u,172u,176u,184u}){auto bad=golden;bad[at]^=0x80;bool accepted=decode_boot_boundary(bad.data(),bad.size(),decoded);const bool expected=(at==148||at==152||at==168||at==176||at==184);assert(accepted==expected);} // Some changes to non-owned register bits legitimately remain valid.
 std::cout<<"Boot owner: single claim, actual full boot boundary, foreign/stale/early commit rejection, cancel/drop, 192-byte cross-language fixture and truncation paths passed\n";
}
