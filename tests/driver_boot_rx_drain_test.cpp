#include "archer/driver_boot_rx_drain.hpp"
#include "archer/usb_transport_state.hpp"
#include <cassert>
#include <iostream>
#include "driver_boot_bus_fixture.hpp"
using namespace archer;
struct Backend {
 struct Request {TransferToken token{};std::uint64_t started=0;DriverRXReceipt receipt{};bool terminal=false,retired=false;};
 std::array<Request,2> requests{};UsbTransportState state;std::uint64_t now=1,wake=0;
 unsigned submits=0,aborts=0;int submit_error=0,timer_error=0;bool partial=false,abort_fail=false;
 Backend(){assert(state.activate(8));}
 std::uint64_t now_us()const{return now;}
 int wake_at(std::uint64_t due){wake=due;return timer_error;}
 DriverBootBulkSubmission submit_rx(std::uint8_t endpoint,unsigned ms){
  assert((endpoint==0x84||endpoint==0x88)&&ms==300);++submits;
  if(submit_error&&!partial)return {submit_error,0};
  auto& r=requests[endpoint==0x84?0:1];r={};r.started=now;r.token=state.reserve(endpoint,16384,ms);assert(r.token.ticket);
  if(submit_error){assert(state.begin_cancel(r.token.ticket));r.receipt={false,submit_error,0,false,now,now};r.terminal=true;}
  return {submit_error,r.token.ticket};
 }
 Request& request(std::uint64_t ticket){for(auto& r:requests)if(r.token.ticket==ticket)return r;assert(false);return requests[0];}
 DriverRXReceipt retired_rx(std::uint64_t ticket){
  auto& r=request(ticket);auto* slot=state.find(ticket);
  if(slot){if(slot->phase==TransferPhase::complete)assert(state.begin_cancel(ticket));return {};}
  assert(r.retired&&r.terminal);auto result=r.receipt;result.ready=true;return result;
 }
 void cancel_rx(std::uint64_t ticket){
  ++aborts;auto& r=request(ticket);auto* slot=state.find(ticket);if(!slot)return;
  if(abort_fail)return;
  if(slot->phase!=TransferPhase::cancelling)assert(state.begin_cancel(ticket));
  r.terminal=true;r.receipt={false,-2,0,false,r.started,now};
 }
 void finish(unsigned lane,bool timeout,unsigned bytes=0,int status=0){
  auto& r=requests[lane];assert(state.complete(r.token,status,bytes));r.terminal=true;
  r.receipt={false,status,bytes,timeout,r.started,now};
 }
 void ack(unsigned lane){auto& r=requests[lane];assert(state.cancel_confirmed(r.token));r.retired=true;}
};
struct Run {
 DriverBootRXDrain drain;Backend backend;
 Run(){assert(drain.begin(42,1));assert(!drain.begin(43,1));}
 DriverBootDispatchResult pump(){return drain.pump(backend);}
 void settle(){for(unsigned i=0;i<20;++i)if(pump()!=DriverBootDispatchResult::again)return;assert(false);}
 void arm(){settle();assert(backend.state.active()==2);}
 void complete_quiet(){backend.now+=300000;backend.finish(0,true);backend.finish(1,true);settle();backend.ack(0);backend.ack(1);settle();}
 DriverBootDrainProof proof(){DriverBootDrainProof p;assert(drain.proof(backend.now,backend.state.active(),0,false,p));return p;}
};
void integration(){
 Bus bus;DriverBootSequence sequence;std::uint64_t now=1;
 assert(sequence.begin(driver_bound_firmware,driver_bound_bb,{42,true,true,0},now));
 auto step=[&]{
  auto a=sequence.next(now);if(a.kind==DriverFirmwareActionKind::none)return;
  unsigned value=0,actual=a.width;
  if(a.kind==DriverFirmwareActionKind::read)value=bus.read(a.address,a.width);
  else if(a.kind==DriverFirmwareActionKind::write)bus.write(a.address,a.width,a.value);
  else if(a.kind==DriverFirmwareActionKind::bulk){bus.send({a.frame.data,a.frame.data+a.frame.size});actual=a.frame.size;}
  else{now=a.due_us;bus.pause();actual=0;}
  assert(sequence.complete_retired_action(a,0,value,actual,now));
 };
 for(unsigned i=0;i<20000&&sequence.phase()!=DriverBootPhase::await_drain;++i)step();
 assert(sequence.phase()==DriverBootPhase::await_drain&&(bus.r[0x74]&(1u<<28)));
 Backend rx;rx.now=now;DriverBootRXDrain drain;assert(drain.begin(42,now));
 auto settle=[&]{for(unsigned i=0;i<20;++i)if(drain.pump(rx)!=DriverBootDispatchResult::again)return;assert(false);};
 settle();rx.now+=300000;rx.finish(0,true);rx.finish(1,true);settle();
 DriverBootDrainProof proof;assert(!drain.proof(rx.now,rx.state.active(),0,false,proof));
 assert(bus.r[0x74]&(1u<<28));rx.ack(0);rx.ack(1);settle();
 assert(drain.proof(rx.now,rx.state.active(),0,false,proof)&&sequence.accept_drain(proof,rx.now));now=rx.now;
 for(unsigned i=0;i<20000&&sequence.phase()!=DriverBootPhase::await_commit;++i)step();
 assert(sequence.phase()==DriverBootPhase::await_commit&&sequence.windows().restored()&&!sequence.success());
}
int main(){
 integration();
 Run valid;valid.arm();valid.backend.now=300001;valid.backend.finish(0,true);valid.backend.finish(1,true);valid.settle();
 for(unsigned i=0;i<10;++i){assert(valid.pump()==DriverBootDispatchResult::waiting);DriverBootDrainProof p;assert(!valid.drain.proof(valid.backend.now,2,2,false,p));}
 valid.backend.ack(0);valid.settle();assert(!valid.drain.done());valid.backend.ack(1);valid.settle();
 assert(valid.drain.done()&&valid.drain.error()==DriverRXDrainError::none);auto p=valid.proof();assert(!p.aborted&&p.quiet_us==300000&&p.epoch==42);
 assert(!valid.drain.proof(valid.backend.now,0,0,true,p)&&!valid.drain.proof(valid.backend.now,0,1,false,p));
 valid.backend.now+=10001;assert(!valid.drain.proof(valid.backend.now,0,0,false,p));valid.settle();assert(!valid.drain.done()&&valid.backend.state.active()==2);valid.complete_quiet();assert(!valid.proof().aborted);
 // A busy endpoint is rearmed while the other still has an outstanding read.
 Run busy;busy.arm();busy.backend.now=100001;busy.backend.finish(0,false,80);busy.settle();busy.backend.ack(0);busy.settle();
 assert(busy.backend.submits==3&&busy.backend.state.active()==2&&busy.drain.discarded()==1);
 busy.backend.now=300001;busy.backend.finish(1,true);busy.settle();busy.backend.ack(1);busy.settle();
 busy.backend.now=400001;busy.backend.finish(0,true);busy.settle();busy.backend.ack(0);busy.settle();
 assert(!busy.drain.done()&&busy.backend.state.active()==2); // Only 200ms overlap, not 250ms.
 busy.complete_quiet();assert(busy.drain.done()&&!busy.proof().aborted&&busy.proof().quiet_us==300000);
 // Delayed callback dispatch must not inflate a short actual USB interval.
 Run late;late.arm();late.backend.now=100001;late.backend.finish(0,true);late.backend.finish(1,true);late.backend.now=600001;late.settle();late.backend.ack(0);late.backend.ack(1);late.settle();
 assert(!late.drain.done()&&late.backend.state.active()==2);late.complete_quiet();assert(!late.proof().aborted);
 Run stale;stale.arm();stale.backend.now=300001;stale.backend.finish(0,true);stale.backend.finish(1,true);stale.backend.now=500001;stale.settle();stale.backend.ack(0);stale.backend.ack(1);stale.settle();
 assert(!stale.drain.done()&&stale.backend.state.active()==2);stale.complete_quiet();assert(!stale.proof().aborted);
 // Timeout with bytes and successful zero-length packets are activity, not silence.
 for(unsigned bytes:{0u,32u}){Run activity;activity.arm();activity.backend.now+=100;activity.backend.finish(0,bytes!=0,bytes);activity.settle();activity.backend.ack(0);activity.settle();assert(activity.drain.discarded()==1&&!activity.drain.done());}
 Run timeout;timeout.arm();timeout.backend.now=3000001;timeout.settle();assert(!timeout.drain.done()&&timeout.backend.aborts==2);
 for(unsigned i=0;i<10;++i)assert(timeout.pump()==DriverBootDispatchResult::waiting);
 timeout.backend.ack(0);timeout.backend.ack(1);timeout.settle();assert(timeout.proof().aborted&&timeout.drain.error()==DriverRXDrainError::deadline);
 Run cancelled;cancelled.arm();cancelled.drain.cancel();cancelled.settle();cancelled.backend.ack(0);cancelled.backend.ack(1);cancelled.settle();assert(cancelled.proof().aborted&&cancelled.drain.error()==DriverRXDrainError::cancelled);
 Run abort;abort.arm();abort.backend.abort_fail=true;abort.drain.cancel();abort.settle();for(unsigned i=0;i<10;++i)assert(abort.pump()==DriverBootDispatchResult::waiting);assert(!abort.drain.done());abort.drain.abandon();DriverBootDrainProof no_proof;assert(!abort.drain.proof(abort.backend.now,0,0,false,no_proof));
 for(bool partial:{false,true}){Run failure;failure.backend.submit_error=-4;failure.backend.partial=partial;failure.settle();if(partial){assert(!failure.drain.done());failure.backend.ack(0);failure.settle();}assert(failure.proof().aborted&&failure.drain.error()==DriverRXDrainError::io);}
 Run timer;timer.backend.timer_error=-5;timer.settle();assert(timer.proof().aborted&&!timer.backend.submits&&timer.drain.error()==DriverRXDrainError::timer);
 Run malformed;malformed.arm();malformed.backend.now=300001;malformed.backend.finish(0,true);malformed.backend.requests[0].receipt.ended_us=300002;malformed.settle();malformed.backend.ack(0);malformed.settle();malformed.backend.ack(1);malformed.settle();assert(malformed.proof().aborted&&malformed.drain.error()==DriverRXDrainError::clock);
 Run overflow;overflow.arm();for(unsigned i=0;i<1025;++i){overflow.backend.now+=1;overflow.backend.finish(0,false,1);overflow.settle();overflow.backend.ack(0);overflow.settle();}
 assert(overflow.drain.error()==DriverRXDrainError::overflow&&!overflow.drain.done());overflow.backend.ack(1);overflow.settle();assert(overflow.proof().aborted&&overflow.proof().discarded==1025);
 DriverBootRXDrain invalid;assert(!invalid.begin(0,1));assert(!invalid.begin(1,~std::uint64_t(0)));
 std::cout<<"RX drain: simultaneous endpoints, measured interval overlap, 1025-buffer bound, withheld retirement, timeout/data/ZLP, delayed callback, cancellation and failure paths passed\n";
}
