#include "archer/driver_boot_recovery_ipc.hpp"
#include "driver_boot_owner_fixture.hpp"
#include <fstream>
#include <iostream>
using namespace archer;
static unsigned checks=0;static void check(bool v){++checks;assert(v);}
template<unsigned N>static std::array<std::uint8_t,N> fixture(const char* path){std::array<std::uint8_t,N> b{};std::ifstream in(path,std::ios::binary);in.read(reinterpret_cast<char*>(b.data()),N);assert(in.gcount()==N);return b;}
int main(int argc,char**){
 const auto reserve=fixture<224>("tests/fixtures/recovery-reserve-stage211.bin");const auto receipt=fixture<248>("tests/fixtures/recovery-receipt-stage211.bin");
 const auto activation=fixture<152>("tests/fixtures/recovery-activate-stage211.bin");
 if(argc==2){
  auto liveBytes=fixture<136>("tests/fixtures/boot-ipc-stage201.bin");BootIPCFrame live;assert(decode_boot_ipc(liveBytes.data(),liveBytes.size(),live));
  BootIPCMetadataSession channel;assert(channel.open(live,true));
  std::array<std::uint8_t,224> input{};std::cin.read(reinterpret_cast<char*>(input.data()),input.size());assert(std::cin.gcount()==input.size());
  BootRecoveryReserveIPC request;assert(decode_recovery_reserve(input.data(),input.size(),request));assert(channel.accept(request.query));
  DriverBootRecoveryReservation reservation;std::array<std::uint32_t,6> cold{2147484529u,205724983u,201326592u,2163408896u,1u,0u};
  BootRecoveryReceiptIPC proof;proof.reservation=request;proof.ticket.fill(8);
  assert(reservation.reserve(request.query,live,request.prior,cold,100,900,1000,proof.ticket,true));
  std::array<std::uint8_t,248> reply{};assert(encode_recovery_receipt(proof,reply.data(),reply.size()));std::cout.write(reinterpret_cast<const char*>(reply.data()),reply.size());std::cout.flush();
  std::array<std::uint8_t,152> activate{};std::cin.read(reinterpret_cast<char*>(activate.data()),activate.size());assert(std::cin.gcount()==activate.size());
  BootRecoveryActivateIPC prepared;assert(decode_recovery_activate(activate.data(),activate.size(),prepared));assert(channel.accept(prepared.prepare));
  assert(reservation.consume(prepared.prepare,prepared.ticket.data(),16,1500));DriverBootOwner owner;assert(reservation.permits_prepare(prepared.prepare)&&owner.claim(prepared.prepare,live));
  assert(!reservation.consume(prepared.prepare,prepared.ticket.data(),16,1501));
  std::cout.write(reinterpret_cast<const char*>(activate.data()),activate.size());std::cout.flush();
  OwnerBootRun run;run.start(live.epoch);run.ready();DriverBootBoundaryFacts facts;assert(run.sequence.boundary(facts));
  std::array<std::uint8_t,136> command{};std::cin.read(reinterpret_cast<char*>(command.data()),command.size());assert(std::cin.gcount()==command.size());BootIPCFrame query;
  assert(decode_boot_ipc(command.data(),command.size(),query)&&channel.accept(query));BootBoundaryIPC boundary;assert(owner.boundary(query,facts,boundary));
  std::array<std::uint8_t,192> report{};assert(encode_boot_boundary(boundary,report.data(),report.size()));std::cout.write(reinterpret_cast<const char*>(report.data()),report.size());std::cout.flush();
  std::cin.read(reinterpret_cast<char*>(command.data()),command.size());assert(std::cin.gcount()==command.size());BootIPCFrame commit;
  assert(decode_boot_ipc(command.data(),command.size(),commit)&&channel.accept(commit)&&owner.commit(commit,run.sequence)&&run.sequence.success());
  assert(!channel.accept(commit));std::cout.write(reinterpret_cast<const char*>(command.data()),command.size());std::cout.flush();return 0;
 }
 BootRecoveryReserveIPC r;BootRecoveryReceiptIPC p;BootRecoveryActivateIPC a;
 check(decode_recovery_reserve(reserve.data(),reserve.size(),r));check(decode_recovery_receipt(receipt.data(),receipt.size(),p));check(decode_recovery_activate(activation.data(),activation.size(),a));
 std::array<std::uint8_t,224> rr{};std::array<std::uint8_t,248> pp{};std::array<std::uint8_t,152> aa{};
 check(encode_recovery_reserve(r,rr.data(),rr.size())&&rr==reserve);check(encode_recovery_receipt(p,pp.data(),pp.size())&&pp==receipt);check(encode_recovery_activate(a,aa.data(),aa.size())&&aa==activation);
 for(unsigned n=0;n<224;++n)check(!decode_recovery_reserve(reserve.data(),n,r));for(unsigned n=0;n<248;++n)check(!decode_recovery_receipt(receipt.data(),n,p));for(unsigned n=0;n<152;++n)check(!decode_recovery_activate(activation.data(),n,a));
 for(unsigned at:{0u,8u,10u,12u,72u,88u,96u,104u}){auto b=reserve;b[at]^=0xff;check(!decode_recovery_reserve(b.data(),b.size(),r));}
 auto b=receipt;boot_put_le(b.data()+240,2000001,8);check(!decode_recovery_receipt(b.data(),b.size(),p));
 b=receipt;for(unsigned i=0;i<16;++i)b[224+i]=0;check(!decode_recovery_receipt(b.data(),b.size(),p));
 BootIPCFrame ordinary;check(!decode_boot_ipc(reserve.data(),reserve.size(),ordinary));check(!decode_boot_ipc(receipt.data(),receipt.size(),ordinary));check(!decode_boot_ipc(activation.data(),activation.size(),ordinary));
 std::cout<<"Recovery IPC C++: "<<checks<<" checks; three independent wire fixtures, truncations, type isolation and strict grant; simulated endpoint only\n";
}
