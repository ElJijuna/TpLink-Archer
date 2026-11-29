#include "archer/driver_boot_sequence.hpp"
#include "archer/rf_power.hpp"
#include "BoundFirmware.hpp"
#include "../artifacts/boot_payload.hpp"
#include <cassert>
#include <iostream>
#include <map>
#include <tuple>
#include <vector>
#include "driver_boot_bus_fixture.hpp"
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
