#pragma once
#include "archer/driver_power_windows.hpp"
namespace archer {
struct DriverBBWrite {std::uint32_t address,value;};
struct DriverBBTable {const DriverBBWrite* writes=nullptr;std::uint32_t count=0;};
// Facts supplied by the exclusive transport/durable-state owner. This pure
// coordinator neither acquires ownership nor creates/persists these receipts.
struct DriverBootAdmission {std::uint64_t epoch=0;bool interface_owned=false,fence_dirty=false;unsigned active_requests=0;};
struct DriverBootDrainProof {
 std::uint64_t epoch=0,quiet_us=0;unsigned active_requests=0,cancel_pending=0,discarded=0;
 bool control_pending=false,aborted=false;
};
struct DriverBootCommitProof {std::uint64_t epoch=0;bool durable=false,fence_clean=false;unsigned reserved=0,available=0;};
struct DriverBootBoundaryFacts {
 bool cold_verified=false,windows_restored=false;
 unsigned firmware_frames=0,bb_writes=0;std::uint32_t firmware_control=0,bb_control=0;
 DriverBootDrainProof drain{};std::uint64_t quiet_age_at_accept_us=0;
};
enum class DriverBootPhase {idle,opening,download,post,restore_rf,verify,await_drain,restore_wlan,await_commit,complete,failed};
enum class DriverBootError {none,admission,images,bb_table,window,firmware,post,verify,drain,cancelled,disconnected,clock};
class DriverBootSequence {
 DriverPowerWindows windows_;DriverFirmwareEngine firmware_;
 DriverBootPhase phase_=DriverBootPhase::idle;DriverBootError error_=DriverBootError::none;
 std::array<DriverFirmwareImage,2> images_{};DriverBBTable table_{};
 std::uint64_t epoch_=0,ticket_=1,last_=0,post_deadline_=0,drain_deadline_=0;
 DriverFirmwareAction pending_{},inner_{};unsigned post_=0,verify_=0;std::uint32_t scratch_=0;
 bool cancelled_=false,drain_verified_=false,cold_verified_=false;
 std::uint32_t verified_fw_=0,verified_bb_=0;DriverBootDrainProof accepted_drain_{};std::uint64_t drain_age_=0;
 void error(DriverBootError e){if(error_==DriverBootError::none)error_=e;}
 void rf_close(std::uint64_t now){
  if(!windows_.close_rf(now,error_==DriverBootError::none)){windows_.abandon();phase_=DriverBootPhase::failed;return;}
  phase_=DriverBootPhase::restore_rf;
 }
 void wlan_close(std::uint64_t now){
  if(!windows_.finish_wlan(now)){windows_.abandon();phase_=DriverBootPhase::failed;return;}
  phase_=DriverBootPhase::restore_wlan;
 }
 DriverFirmwareAction tagged(DriverFirmwareAction action){
  if(action.kind==DriverFirmwareActionKind::none)return action;
  inner_=action;action.epoch=epoch_;action.ticket=ticket_++;pending_=action;return action;
 }
 DriverFirmwareAction post_action(std::uint64_t now){
  DriverFirmwareAction a;a.width=4;
  if(post_==0){a.kind=DriverFirmwareActionKind::read;a.address=0x84;a.width=1;}
  else if(post_==1){a.kind=DriverFirmwareActionKind::write;a.address=0x84;a.width=1;a.value=scratch_|3;}
  else if(post_==2){a.kind=DriverFirmwareActionKind::write;a.address=0x842c;a.value=0x7ff97ff9;}
  else if(post_<3+table_.count){a.kind=DriverFirmwareActionKind::write;const auto& w=table_.writes[post_-3];a.address=w.address;a.value=w.value;}
  else switch(post_-3-table_.count){
   case 0:a.kind=DriverFirmwareActionKind::read;a.address=0x84;break;
   case 1:a.kind=DriverFirmwareActionKind::write;a.address=0x84;a.value=scratch_|5;break;
   case 2:a.kind=DriverFirmwareActionKind::read;a.address=0x20000;break;
   case 3:a.kind=DriverFirmwareActionKind::write;a.address=0x20000;a.value=scratch_|4;break;
   case 4:a.kind=DriverFirmwareActionKind::delay;a.due_us=now+10000;break;
   default:break;
  }
  return a;
 }
public:
 static bool valid_table(DriverBBTable t){
  if(!t.writes||!t.count||t.count>16384)return false;
  for(unsigned i=0;i<t.count;++i)if(t.writes[i].address<0x20000||t.writes[i].address>0x2fffc||(t.writes[i].address&3))return false;
  return true;
 }
 bool begin(const std::array<DriverFirmwareImage,2>& images,DriverBBTable table,DriverBootAdmission owner,std::uint64_t now){
  if(phase_!=DriverBootPhase::idle)return false;
  if(!owner.epoch||!owner.interface_owned||!owner.fence_dirty||owner.active_requests||now>std::numeric_limits<std::uint64_t>::max()-120000000){error_=DriverBootError::admission;phase_=DriverBootPhase::failed;return false;}
  if(!DriverFirmwareEngine::valid_images(images)){error_=DriverBootError::images;phase_=DriverBootPhase::failed;return false;}
  if(!valid_table(table)){error_=DriverBootError::bb_table;phase_=DriverBootPhase::failed;return false;}
  epoch_=owner.epoch;last_=now;images_=images;table_=table;
  if(!windows_.begin(epoch_,now,true)){error_=DriverBootError::window;phase_=DriverBootPhase::failed;return false;}
  phase_=DriverBootPhase::opening;return true;
 }
 std::uint64_t epoch()const{return epoch_;}
 DriverBootPhase phase()const{return phase_;}DriverBootError error()const{return error_;}
 const DriverPowerWindows& windows()const{return windows_;}
 const DriverFirmwareEngine& firmware()const{return firmware_;}
 bool success()const{return phase_==DriverBootPhase::complete;}
 bool drain_abort_required()const{return phase_==DriverBootPhase::await_drain&&error_!=DriverBootError::none;}
 DriverFirmwareAction next(std::uint64_t now){
  if(phase_==DriverBootPhase::idle||phase_==DriverBootPhase::failed||phase_==DriverBootPhase::complete)return {};
  if(now<last_)return {};last_=now;
  if(pending_.kind!=DriverFirmwareActionKind::none)return {};
  for(unsigned transitions=0;transitions<8;++transitions){
   if(phase_==DriverBootPhase::opening){
    const auto a=windows_.next(now);if(a.kind!=DriverFirmwareActionKind::none)return tagged(a);
    if(windows_.ready()){
     if(cancelled_){error(DriverBootError::cancelled);rf_close(now);continue;}
     cold_verified_=true;
     if(!firmware_.begin(images_,epoch_,now)){error(DriverBootError::firmware);rf_close(now);continue;}
     phase_=DriverBootPhase::download;continue;
    }
    if(windows_.finished()){error(DriverBootError::window);phase_=DriverBootPhase::failed;}return {};
   }
   if(phase_==DriverBootPhase::download){
    const auto a=firmware_.next(now);if(a.kind!=DriverFirmwareActionKind::none)return tagged(a);
    if(firmware_.error()!=DriverFirmwareError::none){error(DriverBootError::firmware);rf_close(now);continue;}
    if(firmware_.done()){post_deadline_=now+30000000;phase_=DriverBootPhase::post;continue;}return {};
   }
   if(phase_==DriverBootPhase::post){
    if(now>=post_deadline_||cancelled_){error(cancelled_?DriverBootError::cancelled:DriverBootError::post);rf_close(now);continue;}
    const auto a=post_action(now);if(a.kind!=DriverFirmwareActionKind::none)return tagged(a);
    rf_close(now);continue;
   }
   if(phase_==DriverBootPhase::restore_rf){
    const auto a=windows_.next(now);if(a.kind!=DriverFirmwareActionKind::none)return tagged(a);
    if(windows_.wlan_held()){
     if(windows_.restoration_error()!=DriverWindowError::none)error(DriverBootError::window);
     if(error_!=DriverBootError::none){wlan_close(now);continue;}
     phase_=DriverBootPhase::verify;continue;
    }
    if(windows_.finished()){error(DriverBootError::window);phase_=DriverBootPhase::failed;}return {};
   }
   if(phase_==DriverBootPhase::verify){
    if(cancelled_){error(DriverBootError::cancelled);wlan_close(now);continue;}
    if(verify_==2){phase_=DriverBootPhase::await_drain;drain_deadline_=now+3000000;return {};}
    DriverFirmwareAction a;a.kind=DriverFirmwareActionKind::read;a.address=verify_?0x84:0x1e0;return tagged(a);
   }
   if(phase_==DriverBootPhase::await_drain){
    if(now>=drain_deadline_)error(DriverBootError::drain);
    // Do not restore WLAN while the RX owner may still have pending requests.
    return {};
   }
   if(phase_==DriverBootPhase::restore_wlan){
    const auto a=windows_.next(now);if(a.kind!=DriverFirmwareActionKind::none)return tagged(a);
    if(windows_.finished()){
     if(!windows_.restored())error(DriverBootError::window);
     phase_=error_==DriverBootError::none&&drain_verified_?DriverBootPhase::await_commit:DriverBootPhase::failed;
    }return {};
   }
   return {};
  }return {};
 }
 // Dispatcher contract: call only after the native request is terminal AND its
 // action/buffer retirement is acknowledged. Values alone are not that proof.
 bool complete_retired_action(const DriverFirmwareAction& action,std::int32_t status,std::uint32_t value,unsigned actual,std::uint64_t now){
  if(pending_.kind==DriverFirmwareActionKind::none||action.epoch!=epoch_||action.ticket!=pending_.ticket||now<last_)return false;
  last_=now;const auto phase=phase_;
  bool consumed=true;
  if(phase==DriverBootPhase::opening||phase==DriverBootPhase::restore_rf||phase==DriverBootPhase::restore_wlan){
   consumed=windows_.complete(inner_,status,value,actual,now);
  }else if(phase==DriverBootPhase::download){
   if(cancelled_)firmware_.cancel();
   else {consumed=firmware_.complete(inner_,status,value,actual,now);
    if(firmware_.error()!=DriverFirmwareError::none)consumed=true;}
  }else if(phase==DriverBootPhase::post||phase==DriverBootPhase::verify){
   if(pending_.kind==DriverFirmwareActionKind::delay&&now<pending_.due_us&&!status)return false;
   const bool bad=status||(pending_.kind!=DriverFirmwareActionKind::delay&&actual!=pending_.width)||
                  (pending_.kind==DriverFirmwareActionKind::read&&(value==0xeaeaeaea||value==0xdeadbeef));
   if(bad||cancelled_){error(cancelled_?DriverBootError::cancelled:phase==DriverBootPhase::post?DriverBootError::post:DriverBootError::verify);}
   else if(phase==DriverBootPhase::post){if(pending_.kind==DriverFirmwareActionKind::read)scratch_=value;++post_;}
   else if((value&(verify_?0x300007u:0xc00003fu))!=(verify_?0x300007u:0xc000022u))error(DriverBootError::verify);
   else {if(verify_)verified_bb_=value;else verified_fw_=value;++verify_;}
  }else return false;
  if(!consumed)return false;pending_={};inner_={};
  if(phase==DriverBootPhase::download&&firmware_.error()!=DriverFirmwareError::none){error(cancelled_?DriverBootError::cancelled:DriverBootError::firmware);rf_close(now);}
  if((phase==DriverBootPhase::post||phase==DriverBootPhase::verify)&&error_!=DriverBootError::none){if(phase==DriverBootPhase::post)rf_close(now);else wlan_close(now);}
  return true;
 }
 bool accept_drain(DriverBootDrainProof proof,std::uint64_t now,std::uint64_t quiet_age_at_accept_us=0){
  if(phase_!=DriverBootPhase::await_drain||proof.epoch!=epoch_||now<last_)return false;last_=now;
  if(now>=drain_deadline_||proof.discarded>1024||proof.aborted)error(DriverBootError::drain);
  if(proof.active_requests||proof.cancel_pending||proof.control_pending)return false;
  if(error_==DriverBootError::none&&(proof.quiet_us<250000||proof.quiet_us>3000000||quiet_age_at_accept_us>10000))return false;
  drain_verified_=error_==DriverBootError::none;accepted_drain_=proof;drain_age_=quiet_age_at_accept_us;
  wlan_close(now);return true;
 }
 bool boundary(DriverBootBoundaryFacts& out)const{
  if(phase_!=DriverBootPhase::await_commit||error_!=DriverBootError::none||!cold_verified_||!drain_verified_||!windows_.restored()||!firmware_.done()||pending_.kind!=DriverFirmwareActionKind::none)return false;
  out={cold_verified_,windows_.restored(),firmware_.frames_sent(),table_.count,verified_fw_,verified_bb_,accepted_drain_,drain_age_};return true;
 }
 bool commit(DriverBootCommitProof proof){
  if(phase_!=DriverBootPhase::await_commit||proof.epoch!=epoch_||!proof.durable||!proof.fence_clean||proof.reserved!=2||proof.available!=254)return false;
  phase_=DriverBootPhase::complete;return true;
 }
 void cancel(std::uint64_t now){
  if(phase_==DriverBootPhase::idle||phase_==DriverBootPhase::failed||phase_==DriverBootPhase::complete)return;
  cancelled_=true;error(DriverBootError::cancelled);
  if(phase_==DriverBootPhase::opening||phase_==DriverBootPhase::restore_rf||phase_==DriverBootPhase::restore_wlan)windows_.request_cancel(now);
  // Pending requests must retire before the next cleanup action can be issued.
  if(pending_.kind!=DriverFirmwareActionKind::none)return;
  if(phase_==DriverBootPhase::download){firmware_.cancel();rf_close(now);}
  else if(phase_==DriverBootPhase::post)rf_close(now);
  else if(phase_==DriverBootPhase::verify)wlan_close(now);
  else if(phase_==DriverBootPhase::await_commit)phase_=DriverBootPhase::failed;
 }
 void abandon(){
  if(phase_==DriverBootPhase::idle||phase_==DriverBootPhase::complete||phase_==DriverBootPhase::failed)return;
  error(DriverBootError::disconnected);windows_.abandon();firmware_.cancel();pending_={};phase_=DriverBootPhase::failed;
 }
};
}
