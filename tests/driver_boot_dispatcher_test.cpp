#include "archer/driver_boot_dispatcher.hpp"
#include "archer/usb_transport_state.hpp"
#include "driver_boot_bus_fixture.hpp"
#include <cassert>
#include <iostream>
using namespace archer;
struct Backend {
 Bus bus;UsbTransportState state;TransferToken token{};
 std::uint64_t now=1,wake=0;unsigned submissions=0,retirements=0,controls=0,wakes=0;
 int submit_error=0,wake_error=0,control_error=0;bool partial_failure=false,abort_failure=false,terminal=false,retired=false,short_io=false;
 DriverBootBulkReceipt cached{};DriverBootDispatcher* cancel_dispatcher=nullptr;DriverBootSequence* cancel_sequence=nullptr;
 Backend(){assert(state.activate(77));}
 std::uint64_t now_us()const{return now;}
 std::int32_t read(unsigned a,unsigned w,std::uint32_t& value){++controls;if(control_error)return control_error;value=bus.read(a,w);return 0;}
 std::int32_t write(unsigned a,unsigned w,std::uint32_t value){++controls;if(control_error)return control_error;bus.write(a,w,value);return 0;}
 std::int32_t wake_at(std::uint64_t due){++wakes;if(wake_error)return wake_error;wake=due;return 0;}
 DriverBootBulkSubmission submit_bulk(const DriverFirmwareAction& action){
  ++submissions;terminal=retired=false;cached={};
  if(submit_error&&!partial_failure)return {submit_error,0};
  token=state.reserve(action.endpoint,action.frame.size,2000);assert(token.ticket);
  if(submit_error){if(!abort_failure)assert(state.begin_cancel(token.ticket));cached={false,submit_error,0};}
  else bus.send({action.frame.data,action.frame.data+action.frame.size});
  if(cancel_dispatcher){auto* d=cancel_dispatcher;cancel_dispatcher=nullptr;d->cancel(*cancel_sequence,*this);}
  return {submit_error,token.ticket};
 }
 DriverBootBulkReceipt retired_bulk(std::uint64_t ticket){
  assert(ticket==token.ticket);
  auto* slot=state.find(ticket);
  if(slot){
   if(slot->phase==TransferPhase::complete){cached={false,slot->kind==TransferKind::short_write?-2:slot->status,slot->actual};assert(state.begin_cancel(ticket));}
   return {};
  }
  assert(retired);cached.ready=true;return cached;
 }
 void finish(){auto* slot=state.find(token.ticket);assert(slot&&slot->phase==TransferPhase::pending);assert(state.complete(token,0,slot->requested-(short_io?1:0)));terminal=true;}
 void acknowledge(){assert(state.cancel_confirmed(token));retired=true;++retirements;}
 void cancel_bulk(std::uint64_t ticket){cached={false,-3,0};assert(state.begin_cancel(ticket));}
};
struct Run {
 DriverBootSequence sequence;DriverBootDispatcher dispatcher;Backend backend;
 unsigned blocked_checks=0;
 Run(){assert(sequence.begin(driver_bound_firmware,driver_bound_bb,{42,true,true,0},1));}
 DriverBootDispatchResult pump(){return dispatcher.pump(sequence,backend);}
 void until_bulk(){
  for(unsigned i=0;i<30000&&!dispatcher.bulk_ticket();++i){
   const auto result=pump();assert(result!=DriverBootDispatchResult::quarantined);
   if(result==DriverBootDispatchResult::waiting&&!dispatcher.bulk_ticket()){
    assert(backend.wake>backend.now);backend.now=backend.wake;backend.bus.pause();
   }
  }assert(dispatcher.bulk_ticket());
 }
 void drive(){
  for(unsigned i=0;i<30000;++i){
   const auto result=pump();assert(result!=DriverBootDispatchResult::quarantined);
   if(sequence.phase()==DriverBootPhase::failed)return;
   if(sequence.phase()==DriverBootPhase::await_drain){assert(sequence.accept_drain({42,250000,0,0,0,false,false},backend.now));continue;}
   if(sequence.phase()==DriverBootPhase::await_commit)return;
   if(result==DriverBootDispatchResult::waiting){
    if(dispatcher.bulk_ticket()){
     auto* slot=backend.state.find(dispatcher.bulk_ticket());assert(slot);
     if(slot->phase==TransferPhase::pending)backend.finish();
     else {
      assert(slot->phase==TransferPhase::cancelling);
      const auto controls=backend.controls,submissions=backend.submissions;
      for(unsigned n=0;n<3;++n){assert(pump()==DriverBootDispatchResult::waiting);++blocked_checks;}
      assert(backend.controls==controls&&backend.submissions==submissions);
      backend.acknowledge();
     }
    }else{assert(backend.wake>backend.now);backend.now=backend.wake;backend.bus.pause();}
   }
  }assert(false);
 }
};
int main(){
 Run valid;valid.drive();assert(valid.sequence.phase()==DriverBootPhase::await_commit&&!valid.sequence.success());
 assert(valid.backend.submissions==212&&valid.backend.retirements==212&&valid.blocked_checks==636);
 assert(valid.sequence.windows().restored()&&!valid.dispatcher.pending());
 assert(valid.sequence.commit({42,true,true,2,254}));
 // No-ticket failure is observed immediately; partial creation is not retired until acknowledgement.
 for(bool partial:{false,true}){
  Run failure;failure.backend.submit_error=-4;failure.backend.partial_failure=partial;failure.drive();
  assert(failure.sequence.error()==DriverBootError::firmware&&failure.sequence.windows().restored());
  assert(failure.backend.retirements==(partial?1u:0u));
 }
 Run uncertain;uncertain.backend.submit_error=-4;uncertain.backend.partial_failure=true;uncertain.backend.abort_failure=true;
 uncertain.until_bulk();const auto uncertain_controls=uncertain.backend.controls;
 for(unsigned i=0;i<10;++i)assert(uncertain.pump()==DriverBootDispatchResult::waiting);
 assert(uncertain.backend.controls==uncertain_controls&&uncertain.backend.state.active()==1);
 uncertain.dispatcher.abandon(uncertain.sequence);assert(!uncertain.sequence.success());
 Run shorted;shorted.backend.short_io=true;shorted.drive();assert(shorted.sequence.error()==DriverBootError::firmware&&shorted.sequence.windows().restored());
 Run scheduling;scheduling.backend.wake_error=-5;scheduling.drive();assert(!scheduling.sequence.success()&&scheduling.sequence.phase()==DriverBootPhase::failed);
 Run control;control.backend.control_error=-6;control.drive();assert(control.sequence.error()==DriverBootError::window);
 Run cancellation;
 cancellation.until_bulk();
 auto& c=cancellation;c.dispatcher.cancel(c.sequence,c.backend);
 assert(c.pump()==DriverBootDispatchResult::waiting);const auto before=c.backend.controls;
 for(unsigned i=0;i<5;++i)assert(c.pump()==DriverBootDispatchResult::waiting);
 assert(c.backend.controls==before);c.backend.acknowledge();c.drive();assert(c.sequence.error()==DriverBootError::cancelled&&c.sequence.windows().restored());
 Run reentrant;reentrant.backend.cancel_dispatcher=&reentrant.dispatcher;reentrant.backend.cancel_sequence=&reentrant.sequence;
 reentrant.drive();assert(reentrant.sequence.error()==DriverBootError::cancelled&&reentrant.sequence.windows().restored()&&reentrant.backend.retirements==1);
 Run delay;
 while(!delay.backend.wake)assert(delay.pump()!=DriverBootDispatchResult::quarantined);
 const auto armed=delay.backend.wake;const auto count=delay.backend.wakes;
 assert(delay.pump()==DriverBootDispatchResult::waiting&&delay.backend.wake==armed&&delay.backend.wakes==count+1);
 delay.drive();assert(delay.sequence.phase()==DriverBootPhase::await_commit);
 Run lost;lost.until_bulk();const auto writes=lost.backend.controls;
 lost.dispatcher.abandon(lost.sequence);lost.backend.now+=100000000;
 assert(lost.pump()==DriverBootDispatchResult::idle&&lost.backend.controls==writes&&lost.backend.state.active()==1);
 // Transport resources remain owned until the separate Stop/abort/Cancel barrier retires them.
 assert(!lost.sequence.success());
 std::cout<<"Boot dispatcher: 212 terminal/retirement barriers, 636 withheld-ack checks, submission/short/control/timer failures, cancellation, early timer and Stop passed\n";
}
