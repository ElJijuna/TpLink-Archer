#pragma once
#include "archer/driver_boot_owner.hpp"
#include "driver_boot_bus_fixture.hpp"
#include <cassert>
struct OwnerBootRun {
 Bus bus;archer::DriverBootSequence sequence;std::uint64_t now=1;
 void start(std::uint64_t epoch){assert(sequence.begin(driver_bound_firmware,driver_bound_bb,{epoch,true,true,0},now));}
 void ready(){
  using namespace archer;
  for(unsigned n=0;n<20000&&sequence.phase()!=DriverBootPhase::await_commit;++n){
   auto a=sequence.next(now);
   if(sequence.phase()==DriverBootPhase::await_drain){assert(sequence.accept_drain({sequence.epoch(),300000,0,0,5,false,false},now,3));continue;}
   if(a.kind==DriverFirmwareActionKind::none)continue;
   unsigned value=0,actual=a.width;
   if(a.kind==DriverFirmwareActionKind::read)value=bus.read(a.address,a.width);
   else if(a.kind==DriverFirmwareActionKind::write)bus.write(a.address,a.width,a.value);
   else if(a.kind==DriverFirmwareActionKind::bulk){bus.send({a.frame.data,a.frame.data+a.frame.size});actual=a.frame.size;}
   else{now=a.due_us;bus.pause();actual=0;}
   assert(sequence.complete_retired_action(a,0,value,actual,now));
  }
  assert(sequence.phase()==DriverBootPhase::await_commit&&bus.sent==212);
 }
};
