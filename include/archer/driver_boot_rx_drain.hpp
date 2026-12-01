#pragma once
#include "archer/driver_boot_dispatcher.hpp"
namespace archer {
struct DriverRXReceipt {
 bool ready=false;std::int32_t status=0;unsigned actual=0;
 bool timed_out=false;std::uint64_t started_us=0,ended_us=0;
};
enum class DriverRXDrainError {none,admission,clock,io,timer,deadline,overflow,cancelled,disconnected};
class DriverBootRXDrain {
 struct Lane {std::uint64_t ticket=0,issued=0,start=0,end=0;bool quiet=false,cancel_sent=false;};
 std::array<Lane,2> lanes_{};std::uint64_t epoch_=0,last_=0,deadline_=0,activity_=0,quiet_=0,quiet_end_=0;
 unsigned discarded_=0,turn_=0;bool begun_=false,done_=false,armed_=false;
 DriverRXDrainError error_=DriverRXDrainError::none;
 void fail(DriverRXDrainError e){if(error_==DriverRXDrainError::none)error_=e;for(auto& l:lanes_)l.quiet=false;}
public:
 bool begin(std::uint64_t epoch,std::uint64_t now){
  if(begun_||!epoch||now>std::numeric_limits<std::uint64_t>::max()-3000000)return false;
  begun_=true;epoch_=epoch;last_=now;deadline_=now+3000000;return true;
 }
 bool begun()const{return begun_;}bool done()const{return done_;}
 DriverRXDrainError error()const{return error_;}
 std::uint64_t quiet_age_us(std::uint64_t now)const{return now>=quiet_end_?now-quiet_end_:std::numeric_limits<std::uint64_t>::max();}
 unsigned discarded()const{return discarded_;}
 void cancel(){if(begun_&&!done_)fail(DriverRXDrainError::cancelled);}
 void abandon(){if(begun_&&!done_){fail(DriverRXDrainError::disconnected);done_=true;}}
 // Backend receipts must prove terminal I/O and acknowledged resource retirement.
 template<class Backend> DriverBootDispatchResult pump(Backend& backend){
  if(!begun_)return DriverBootDispatchResult::idle;
  const auto now=backend.now_us();
  if(done_){
   if(error_!=DriverRXDrainError::none)return DriverBootDispatchResult::idle;
   if(now>=quiet_end_&&now-quiet_end_<=10000)return DriverBootDispatchResult::idle;
   done_=false;quiet_=0;for(auto& l:lanes_)l.quiet=false;
  }
  if(now<last_)fail(DriverRXDrainError::clock);else last_=now;
  if(now>=deadline_)fail(DriverRXDrainError::deadline);
  if(!armed_&&error_==DriverRXDrainError::none){
   armed_=true;if(backend.wake_at(deadline_))fail(DriverRXDrainError::timer);
  }
  for(unsigned k=0;k<2;++k){
   const auto i=(turn_+k)%2;auto& l=lanes_[i];if(!l.ticket)continue;
   if(error_!=DriverRXDrainError::none&&!l.cancel_sent){l.cancel_sent=true;backend.cancel_rx(l.ticket);}
   const auto r=backend.retired_rx(l.ticket);if(!r.ready)continue;
   l.ticket=0;l.cancel_sent=false;turn_=1-i;
   if(error_!=DriverRXDrainError::none)return DriverBootDispatchResult::again;
   if(r.status||r.actual>16384){fail(DriverRXDrainError::io);return DriverBootDispatchResult::again;}
   if(r.started_us<l.issued||r.ended_us<r.started_us||r.ended_us>now){fail(DriverRXDrainError::clock);return DriverBootDispatchResult::again;}
   if(r.timed_out&&!r.actual){l.start=r.started_us;l.end=r.ended_us;l.quiet=true;}
   else{
    ++discarded_;if(r.ended_us>activity_)activity_=r.ended_us;
    for(auto& lane:lanes_)lane.quiet=false;
    if(discarded_>1024)fail(DriverRXDrainError::overflow);
   }
   return DriverBootDispatchResult::again;
  }
  if(error_!=DriverRXDrainError::none){
   for(const auto& l:lanes_)if(l.ticket)return DriverBootDispatchResult::waiting;
   done_=true;return DriverBootDispatchResult::idle;
  }
  if(lanes_[0].quiet&&lanes_[1].quiet){
   const auto start=lanes_[0].start>lanes_[1].start?lanes_[0].start:lanes_[1].start;
   const auto end=lanes_[0].end<lanes_[1].end?lanes_[0].end:lanes_[1].end;
   if(end>=start&&end-start>=250000&&end>=activity_&&now>=end&&now-end<=10000){quiet_=end-start;quiet_end_=end;done_=true;return DriverBootDispatchResult::idle;}
   for(auto& l:lanes_)l.quiet=false;
  }
  for(unsigned k=0;k<2;++k){
   const auto i=(turn_+k)%2;auto& l=lanes_[i];if(l.ticket||l.quiet)continue;
   l.issued=backend.now_us();const auto submitted=backend.submit_rx(i?0x88:0x84,300);
   l.ticket=submitted.ticket;turn_=1-i;
   if(submitted.status||!l.ticket)fail(DriverRXDrainError::io);
   return DriverBootDispatchResult::again;
  }
  return DriverBootDispatchResult::waiting;
 }
 bool proof(std::uint64_t now,unsigned active,unsigned cancel_pending,bool control_pending,DriverBootDrainProof& out)const{
  if(!done_||error_==DriverRXDrainError::disconnected||active||cancel_pending||control_pending)return false;
  if(now<last_||(error_==DriverRXDrainError::none&&(now<quiet_end_||now-quiet_end_>10000)))return false;
  for(const auto& l:lanes_)if(l.ticket)return false;
  out={epoch_,quiet_,active,cancel_pending,discarded_,control_pending,error_!=DriverRXDrainError::none};return true;
 }
};
}
