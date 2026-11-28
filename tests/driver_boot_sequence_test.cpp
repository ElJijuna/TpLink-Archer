#include "archer/driver_boot_sequence.hpp"
#include "archer/rf_power.hpp"
#include "BoundFirmware.hpp"
#include "../artifacts/boot_payload.hpp"
#include <cassert>
#include <iostream>
#include <map>
#include <tuple>
#include <vector>
using Trace=std::vector<std::tuple<char,unsigned,unsigned,unsigned>>;
struct Bus:archer::RegisterBus {
 std::map<unsigned,unsigned> r{{0xfc,0x71},{0xf0,0x1000},{0x3f0,0x2200000},{0x1e0,0xc000000},{0x74,0x801004fd},{0,0xc29e},{0xcc,0x29},{0x18,0xabc00000}};
 std::map<unsigned,unsigned> x{{0x41,0},{0xfd,0x33},{0xfe,0x69},{0xe0,0},{0x90,0x90},{0x80,0xc6},{0x81,0xc6},{0x2d,0x30},{0x2e,0x30},{0xe1,0x52},{0xa1,0}};
 Trace trace;unsigned busy_reads=0,busy_remaining=0;bool bad_selector=false;unsigned sent=0;std::vector<std::vector<std::uint8_t>> packets;
 Bus(){r.insert({{0x7880,3},{0xb000,0x430},{0xb010,0x80000000},{0x8420,0x1000},{0x8d00,3},{0x9100,3},{0x904c,0x100}});}
 void send(const std::vector<std::uint8_t>& f){packets.push_back(f);++sent;trace.emplace_back('b',unsigned(f.size()),0,0);
  if((f[3]&63)==13)r[0x1e0]|=1;
  if(sent==driver_bound_firmware[0].count)r[0x1e0]&=~0x200u;
  if(sent==driver_bound_firmware[0].count+driver_bound_firmware[1].count){r[0x1e0]=0xc000022;r[0x84]|=0x300000;}
 }
 unsigned read(unsigned a,unsigned width)override{auto v=r[a];if(a==0x270&&busy_remaining){--busy_remaining;v|=0x80000000u;}trace.emplace_back('r',a,width,v);return v;}
 void write(unsigned a,unsigned width,unsigned v)override{
  trace.emplace_back('w',a,width,v);
  if(a==0x270){const auto offset=v&255,mask=(v>>16)&255;
   if(((v>>24)&3)==1)r[a]=0x1000000|(x[offset]<<8)|(bad_selector&&offset==0xfd?offset^1:offset);
   else{x[offset]=(x[offset]&~mask)|((v>>8)&mask);r[a]=v&0x7fffffff;}
  }else {const unsigned mask=width==1?255u:width==2?65535u:~0u;r[a]=(r[a]&~mask)|(v&mask);}
  if(a==0x88&&v==2&&r[0x1e0]==0xa20)r[0x1e0]|=2;
  if(a==0x270)busy_remaining=busy_reads;
 }
 void pause()override{trace.emplace_back('p',0,0,0);}
 void body(){r[0]|=0x20;r[0xcc]|=0x80;r[0x18]|=1;x[0xe0]|=0x80;x[0x2d]|=2;}
};

using namespace archer;
struct Harness {
 Bus bus;DriverBootSequence seq;std::uint64_t now=1,last_ticket=0;unsigned actions=0;int fail=-1;bool short_bulk=false;
 Harness(){assert(seq.begin(driver_bound_firmware,driver_bound_bb,{42,true,true,0},now));}
 bool step(){
  auto a=seq.next(now);if(a.kind==DriverFirmwareActionKind::none)return false;
  assert(a.ticket>last_ticket);last_ticket=a.ticket;assert(seq.next(now).kind==DriverFirmwareActionKind::none);
  auto stale=a;--stale.ticket;assert(!seq.complete_retired_action(stale,0,0,0,now));
  unsigned actual=a.width,value=0;int status=0;
  if(int(actions++)==fail)status=-1;
  else if(a.kind==DriverFirmwareActionKind::read)value=bus.read(a.address,a.width);
  else if(a.kind==DriverFirmwareActionKind::write)bus.write(a.address,a.width,a.value);
  else if(a.kind==DriverFirmwareActionKind::bulk){bus.send({a.frame.data,a.frame.data+a.frame.size});actual=a.frame.size;if(short_bulk){--actual;short_bulk=false;}}
  else {assert(a.kind==DriverFirmwareActionKind::delay);assert(!seq.complete_retired_action(a,0,0,0,now));now=a.due_us;bus.pause();actual=0;}
  assert(seq.complete_retired_action(a,status,value,actual,now));assert(!seq.complete_retired_action(a,status,value,actual,now));return true;
 }
 void until(DriverBootPhase phase){for(unsigned i=0;i<20000&&seq.phase()!=phase&&seq.phase()!=DriverBootPhase::failed;++i)step();assert(seq.phase()==phase);}
 void retired(){for(unsigned i=0;i<20000&&seq.phase()!=DriverBootPhase::failed;++i){step();if(seq.phase()==DriverBootPhase::await_drain)assert(seq.accept_drain({42,250000,0,0,0,false,false},now));}assert(seq.phase()==DriverBootPhase::failed);}
};
int main(){
 Bus reference;
 with_wlan_io_window(reference,[&]{
  assert(read_chip_identity(reference).analog_id==0x6933);assert(!(reference.read(0x84,4)&0x33)&&reference.read(0x842c,4)==0);
  with_rf_power_window(reference,[&]{
   boot_firmware(reference,trusted_boot_images(),[&](const auto& f){reference.send(f);},[](const char*){},true);
   reference.write(0x84,1,reference.read(0x84,1)|3);reference.write(0x842c,4,0x7ff97ff9);
   for(auto [a,v]:trusted_bb_table)reference.write(a,4,v);
   reference.write(0x84,4,reference.read(0x84,4)|5);reference.write(0x20000,4,reference.read(0x20000,4)|4);reference.pause();
  });
  assert((reference.read(0x1e0,4)&0xc00003f)==0xc000022);assert((reference.read(0x84,4)&0x300007)==0x300007);
 });
 Harness h;h.until(DriverBootPhase::await_drain);
 assert(!h.seq.success()&&(h.bus.r[0x74]&(1u<<28)));
 assert(!h.seq.accept_drain({43,250000,0,0,0,false,false},h.now));
 assert(!h.seq.accept_drain({42,249999,0,0,0,false,false},h.now));
 assert(!h.seq.accept_drain({42,250000,1,0,0,false,false},h.now));
 assert(h.seq.accept_drain({42,250000,0,0,0,false,false},h.now));h.until(DriverBootPhase::await_commit);
 assert(reference.trace==h.bus.trace&&reference.packets==h.bus.packets&&reference.r==h.bus.r&&reference.x==h.bus.x);
 assert(!h.seq.commit({42,false,true,2,254}));assert(!h.seq.commit({42,true,true,3,253}));assert(!h.seq.commit({43,true,true,2,254}));
 assert(h.seq.commit({42,true,true,2,254})&&h.seq.success());
 Harness shorted;shorted.short_bulk=true;shorted.retired();assert(shorted.seq.error()==DriverBootError::firmware&&shorted.seq.windows().restored());
 Harness late;late.until(DriverBootPhase::download);auto action=late.seq.next(late.now);assert(action.kind!=DriverFirmwareActionKind::none);
 late.now+=30000000;assert(late.seq.complete_retired_action(action,0,0,action.width,late.now));late.retired();assert(late.seq.windows().restored());
 Harness cancelled;cancelled.until(DriverBootPhase::download);action=cancelled.seq.next(cancelled.now);cancelled.seq.cancel(cancelled.now);
 assert(cancelled.seq.next(cancelled.now).kind==DriverFirmwareActionKind::none);assert(cancelled.seq.complete_retired_action(action,-1,0,0,cancelled.now));cancelled.retired();assert(cancelled.seq.windows().restored());
 Harness drain;drain.until(DriverBootPhase::await_drain);drain.now+=3000000;drain.seq.next(drain.now);assert(drain.seq.drain_abort_required());
 assert(!drain.seq.accept_drain({42,0,0,1,0,false,true},drain.now));assert(drain.bus.r[0x74]&(1u<<28));
 assert(drain.seq.accept_drain({42,0,0,0,0,false,true},drain.now));drain.retired();assert(drain.seq.windows().restored());
 Harness lost;lost.step();lost.seq.abandon();assert(lost.seq.phase()==DriverBootPhase::failed&&!lost.seq.success());
 DriverBootSequence invalid;assert(!invalid.begin(driver_bound_firmware,driver_bound_bb,{42,false,true,0},1));
 DriverBBWrite bad{0x20001,0};DriverBootSequence table;assert(!table.begin(driver_bound_firmware,{&bad,1},{42,true,true,0},1));
 unsigned faults=0;
 for(unsigned i=0;i<h.actions;++i){Harness failure;failure.fail=int(i);failure.retired();assert(!failure.seq.success());++faults;}
 std::cout<<"Boot sequence: exact legacy trace, 212 frames, "<<driver_bound_bb.count<<" BB writes, "<<faults<<" failure points, retirement/drain/commit barriers passed\n";
}
