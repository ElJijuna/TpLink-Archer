#pragma once
#include "archer/driver_boot_sequence.hpp"
namespace archer {
struct DriverBootBulkSubmission {std::int32_t status=0;std::uint64_t ticket=0;};
// ready means terminal I/O AND acknowledged retirement; never just a USB callback.
struct DriverBootBulkReceipt {bool ready=false;std::int32_t status=0;unsigned actual=0;};
enum class DriverBootDispatchResult {idle,again,waiting,quarantined};
class DriverBootDispatcher {
 DriverFirmwareAction action_{};std::uint64_t bulk_ticket_=0;
 std::int32_t submission_error_=0;bool cancel_sent_=false,cancel_requested_=false,stopped_=false;
public:
 bool pending()const{return action_.kind!=DriverFirmwareActionKind::none;}
 std::uint64_t bulk_ticket()const{return bulk_ticket_;}
 void abandon(DriverBootSequence& sequence){stopped_=true;sequence.abandon();}
 template<class Backend> void cancel(DriverBootSequence& sequence,Backend& backend){
  if(stopped_)return;
  cancel_requested_=true;sequence.cancel(backend.now_us());
  // Defer Abort to pump: cancellation may arrive reentrantly inside submission.
  // Delays retire only at their due time; Stop instead cancels the source and abandons.
 }
 template<class Backend> DriverBootDispatchResult pump(DriverBootSequence& sequence,Backend& backend){
  if(stopped_)return DriverBootDispatchResult::idle;
  const auto now=backend.now_us();
  if(pending()){
   if(action_.kind==DriverFirmwareActionKind::bulk){
    if(cancel_requested_&&!cancel_sent_){cancel_sent_=true;backend.cancel_bulk(bulk_ticket_);}
    const auto receipt=backend.retired_bulk(bulk_ticket_);
    if(!receipt.ready)return DriverBootDispatchResult::waiting;
    const auto status=submission_error_?submission_error_:receipt.status;
    if(!sequence.complete_retired_action(action_,status,0,receipt.actual,now))return DriverBootDispatchResult::quarantined;
   }else if(action_.kind==DriverFirmwareActionKind::delay){
    if(now<action_.due_us){
     const auto status=backend.wake_at(action_.due_us);
     if(!status)return DriverBootDispatchResult::waiting;
     if(!sequence.complete_retired_action(action_,status,0,0,now))return DriverBootDispatchResult::quarantined;
     action_={};return DriverBootDispatchResult::again;
    }
    if(!sequence.complete_retired_action(action_,0,0,0,now))return DriverBootDispatchResult::quarantined;
   }else return DriverBootDispatchResult::quarantined;
   action_={};bulk_ticket_=0;submission_error_=0;cancel_sent_=false;
   return DriverBootDispatchResult::again;
  }
  action_=sequence.next(now);
  if(!pending())return DriverBootDispatchResult::idle;
  std::uint32_t value=0;std::int32_t status=0;unsigned actual=action_.width;
  switch(action_.kind){
   case DriverFirmwareActionKind::read:status=backend.read(action_.address,action_.width,value);break;
   case DriverFirmwareActionKind::write:status=backend.write(action_.address,action_.width,action_.value);break;
   case DriverFirmwareActionKind::bulk:{
    const auto submitted=backend.submit_bulk(action_);bulk_ticket_=submitted.ticket;submission_error_=submitted.status;
    if(bulk_ticket_)return DriverBootDispatchResult::again; // Observe once even if failure/retirement was synchronous.
    // A backend may return no ticket only when no request/action/buffer remains.
    status=submitted.status?submitted.status:-1;actual=0;break;
   }
   case DriverFirmwareActionKind::delay:
    status=backend.wake_at(action_.due_us);
    if(!status)return DriverBootDispatchResult::waiting;
    actual=0;break;
   default:return DriverBootDispatchResult::quarantined;
  }
  if(!sequence.complete_retired_action(action_,status,value,status?0:actual,backend.now_us()))return DriverBootDispatchResult::quarantined;
  action_={};return DriverBootDispatchResult::again;
 }
};
}
