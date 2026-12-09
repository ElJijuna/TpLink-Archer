#include "archer/driver_boot_recovery.hpp"
#include "archer/driver_boot_owner.hpp"
#include <cassert>
#include <iostream>
using namespace archer;
static unsigned checks=0;
static void check(bool value){++checks;assert(value);}
struct Fixture {
 BootIPCFrame live{},query{},prepare{};BootRecoveryPrior prior{};
 std::array<std::uint32_t,6> cold{2147484529u,205724983u,201326592u,2163408896u,1u,0u};
 std::array<std::uint8_t,16> ticket{};
 Fixture(){
  live.registry=22;live.epoch=2;live.instance.fill(2);live.nonce.fill(3);
  query=live;query.kind=BootIPCKind::status;query.request=3;
  prior.registry=11;prior.epoch=1;prior.instance.fill(1);prior.lease.fill(4);prior.digest.fill(5);prior.generation=7;
  prepare=live;prepare.kind=BootIPCKind::prepare;prepare.request=4;prepare.lease.fill(6);prepare.generation=8;prepare.digest.fill(7);ticket.fill(8);
 }
 bool reserve(DriverBootRecoveryReservation& r,std::uint64_t now=1000)const{return r.reserve(query,live,prior,cold,100,900,now,ticket,true);}
};
int main(){
 Fixture f;
 {
  DriverBootRecoveryReservation r;DriverBootOwner owner;
  check(r.allows_io(false)&&r.permits_prepare(f.prepare));check(f.reserve(r));check(r.phase()==BootRecoveryPhase::held);
  check(!r.allows_io(false)&&!r.allows_io(true)&&!r.permits_prepare(f.prepare));
  check(r.held_by(f.live.nonce.data(),16));check(!f.reserve(r));
  check(r.consume(f.prepare,f.ticket.data(),16,1500));check(r.phase()==BootRecoveryPhase::consumed);
  check(!r.consume(f.prepare,f.ticket.data(),16,1501));check(r.permits_prepare(f.prepare));
  check(owner.claim(f.prepare,f.live));check(!owner.claim(f.prepare,f.live));
  check(!r.allows_io(false)&&r.allows_io(true)&&!owner.allows_boot_io(false)&&owner.allows_boot_io(true));
  auto changed=f.prepare;changed.request++;check(!r.permits_prepare(changed));
  check(r.drop(f.live.nonce.data(),16));check(r.phase()==BootRecoveryPhase::failed);
  check(!r.permits_prepare(f.prepare)&&!f.reserve(r)&&!r.allows_io(false)&&r.allows_io(true));
 }
 for(unsigned mode=0;mode<19;++mode){
  Fixture bad;DriverBootRecoveryReservation r;bool quiet=true;std::uint64_t start=100,end=900,now=1000;
  switch(mode){
   case 0:bad.query.nonce[0]^=1;break;
   case 1:bad.query.registry++;break;
   case 2:bad.query.epoch++;break;
   case 3:bad.query.instance[0]^=1;break;
   case 4:bad.prior.registry=bad.live.registry;break;
   case 5:bad.prior.instance=bad.live.instance;break;
   case 6:bad.prior.generation=std::numeric_limits<std::uint64_t>::max()-1;break;
   case 7:bad.prior.digest.fill(0);break;
   case 8:bad.prior.lease.fill(0);break;
   case 9:bad.ticket.fill(0);break;
   case 10:quiet=false;break;
   case 11:bad.cold[5]=1;break;
   case 12:bad.cold[0]=0xdeadbeef;break;
   case 13:end=99;break;
   case 14:end=1500101;now=end;break;
   case 15:now=899;break;
   case 16:now=10901;break;
   case 17:start=end=now=std::numeric_limits<std::uint64_t>::max();break;
   case 18:bad.query.request=std::numeric_limits<std::uint64_t>::max()-2;break;
  }
  check(!r.reserve(bad.query,bad.live,bad.prior,bad.cold,start,end,now,bad.ticket,quiet));
  check(r.phase()==BootRecoveryPhase::idle);
 }
 for(unsigned mode=0;mode<12;++mode){
  DriverBootRecoveryReservation r;check(f.reserve(r));auto p=f.prepare;auto ticket=f.ticket;
  switch(mode){
   case 0:p.nonce[0]^=1;break;case 1:p.registry++;break;case 2:p.epoch++;break;case 3:p.instance[0]^=1;break;
   case 4:p.request=f.query.request;break;case 5:p.generation=f.prior.generation;break;
   case 6:p.digest=f.prior.digest;break;case 7:p.lease=f.prior.lease;break;case 8:ticket[0]^=1;break;
   case 9:p.digest.fill(0);break;case 10:p.lease.fill(0);break;case 11:p.kind=BootIPCKind::commit;break;
  }
  check(!r.consume(p,ticket.data(),16,1001));check(r.phase()==BootRecoveryPhase::held);
  check(!r.permits_prepare(f.prepare)&&!r.allows_io(false));
  check(r.consume(f.prepare,f.ticket.data(),16,1002));
 }
 for(std::uint64_t now:{999ull,2001000ull,2001001ull}){
  DriverBootRecoveryReservation r;check(f.reserve(r));check(!r.consume(f.prepare,f.ticket.data(),16,now));
  check(r.phase()==BootRecoveryPhase::failed&&!f.reserve(r));
 }
 {
  DriverBootRecoveryReservation r;check(f.reserve(r));auto other=f.live.nonce;other[0]^=1;
  check(!r.drop(other.data(),16)&&r.phase()==BootRecoveryPhase::held);check(r.drop(f.live.nonce.data(),16));check(!r.drop(f.live.nonce.data(),16));
 }
 {
  DriverBootRecoveryReservation r;check(f.reserve(r));auto wrong=f.ticket;wrong[0]^=1;
  check(!r.consume(f.prepare,wrong.data(),16,1900));check(!r.consume(f.prepare,f.ticket.data(),16,1800));check(r.phase()==BootRecoveryPhase::failed);
 }
 {
  std::array<std::uint8_t,boot_recovery_prior_bytes> raw{};boot_put_le(raw.data(),f.prior.registry,8);boot_put_le(raw.data()+8,f.prior.epoch,8);boot_put_le(raw.data()+48,f.prior.generation,8);
  for(unsigned i=0;i<16;++i){raw[16+i]=f.prior.instance[i];raw[32+i]=f.prior.lease[i];}for(unsigned i=0;i<32;++i)raw[56+i]=f.prior.digest[i];
  BootRecoveryPrior decoded;check(decode_recovery_prior(raw.data(),raw.size(),decoded));check(decoded.digest==f.prior.digest&&decoded.generation==7);
  for(unsigned length=0;length<raw.size();++length)check(!decode_recovery_prior(raw.data(),length,decoded));
 }
 std::cout<<"Native recovery reservation: "<<checks<<" checks; cold/idle/session gates, one use, expiry/drop, prepare ownership and 88-byte prior bounds; simulated only\n";
}
