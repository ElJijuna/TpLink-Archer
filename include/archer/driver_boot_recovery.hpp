#pragma once
#include "archer/driver_boot_ipc.hpp"
#include "archer/driver_boot_controls.hpp"
namespace archer {
inline constexpr unsigned boot_recovery_prior_bytes=88;
inline constexpr std::uint64_t boot_recovery_lifetime_us=2000000;
struct BootRecoveryPrior {
 std::uint64_t registry=0,epoch=0,generation=0;
 std::array<std::uint8_t,16> instance{},lease{};
 std::array<std::uint8_t,32> digest{};
};
inline bool valid_recovery_prior(const BootRecoveryPrior& p){
 return p.registry&&p.epoch&&p.generation&&p.generation<std::numeric_limits<std::uint64_t>::max()-1&&
  boot_nonzero(p.instance.data(),16)&&boot_nonzero(p.lease.data(),16)&&boot_nonzero(p.digest.data(),32);
}
inline bool decode_recovery_prior(const std::uint8_t* in,std::size_t size,BootRecoveryPrior& out){
 if(!in||size!=boot_recovery_prior_bytes)return false;
 BootRecoveryPrior p;p.registry=boot_get_le(in,8);p.epoch=boot_get_le(in+8,8);p.generation=boot_get_le(in+48,8);
 for(unsigned i=0;i<16;++i){p.instance[i]=in[16+i];p.lease[i]=in[32+i];}
 for(unsigned i=0;i<32;++i)p.digest[i]=in[56+i];if(!valid_recovery_prior(p))return false;out=p;return true;
}
inline bool encode_recovery_prior(const BootRecoveryPrior& p,std::uint8_t* out,std::size_t size){
 if(!out||size!=boot_recovery_prior_bytes||!valid_recovery_prior(p))return false;
 boot_put_le(out,p.registry,8);boot_put_le(out+8,p.epoch,8);boot_put_le(out+48,p.generation,8);
 for(unsigned i=0;i<16;++i){out[16+i]=p.instance[i];out[32+i]=p.lease[i];}
 for(unsigned i=0;i<32;++i)out[56+i]=p.digest[i];return true;
}
enum class BootRecoveryPhase {idle,held,consumed,failed};
// Queue-confined native reservation. Prior disk facts are claims from the OS-
// authorized host, not attested filesystem state. Caller supplies actual idle
// transport facts and fresh fixed-register reads, never values from an RPC.
class DriverBootRecoveryReservation {
 BootRecoveryPhase phase_=BootRecoveryPhase::idle;
 BootIPCFrame query_{},prepared_{};BootRecoveryPrior prior_{};
 std::array<std::uint8_t,16> ticket_{};
 std::uint64_t issued_=0,last_=0,expires_=0;
 bool same_session(const BootIPCFrame& f)const {
  return f.registry==query_.registry&&f.epoch==query_.epoch&&f.instance==query_.instance&&f.nonce==query_.nonce;
 }
 bool fresh(std::uint64_t now){
  if(now<last_||now<issued_||now>=expires_){phase_=BootRecoveryPhase::failed;return false;}
  last_=now;return true;
 }
public:
 BootRecoveryPhase phase()const{return phase_;}
 bool allows_io(bool pumping)const{return phase_==BootRecoveryPhase::idle||(pumping&&phase_!=BootRecoveryPhase::held);}
 bool held_by(const std::uint8_t* nonce,std::size_t size)const{
  if(!nonce||size!=16||phase_==BootRecoveryPhase::idle)return false;
  for(unsigned i=0;i<16;++i)if(nonce[i]!=query_.nonce[i])return false;return true;
 }
 bool reserve(const BootIPCFrame& query,const BootIPCFrame& live,const BootRecoveryPrior& prior,
   const std::array<std::uint32_t,6>& actual_controls,std::uint64_t read_start,std::uint64_t read_end,
   std::uint64_t now,const std::array<std::uint8_t,16>& random_ticket,bool actual_quiescent){
  if(phase_!=BootRecoveryPhase::idle)return false;
  if(!valid_boot_ipc(query)||query.kind!=BootIPCKind::status||query.request>std::numeric_limits<std::uint64_t>::max()-3||!valid_boot_ipc(live)||live.kind!=BootIPCKind::hello||
     query.registry!=live.registry||query.epoch!=live.epoch||query.instance!=live.instance||query.nonce!=live.nonce||
     !valid_recovery_prior(prior)||prior.registry==live.registry||prior.instance==live.instance||
     !actual_quiescent||classify_driver_boot_controls(actual_controls)!=DriverBootControls::cold_controls_only||
     read_end<read_start||read_end-read_start>1500000||now<read_end||now-read_end>10000||
     now>std::numeric_limits<std::uint64_t>::max()-boot_recovery_lifetime_us||!boot_nonzero(random_ticket.data(),16))return false;
  query_=query;prior_=prior;ticket_=random_ticket;issued_=last_=now;expires_=now+boot_recovery_lifetime_us;phase_=BootRecoveryPhase::held;return true;
 }
 bool consume(const BootIPCFrame& prepare,const std::uint8_t* ticket,std::size_t size,std::uint64_t now){
  if(phase_!=BootRecoveryPhase::held||!fresh(now))return false;
  if(!ticket||size!=16||!valid_boot_ipc(prepare)||prepare.kind!=BootIPCKind::prepare||!same_session(prepare)||
     prepare.request<=query_.request||prepare.generation!=prior_.generation+1||prepare.digest==prior_.digest||prepare.lease==prior_.lease)return false;
  for(unsigned i=0;i<16;++i)if(ticket[i]!=ticket_[i])return false;
  prepared_=prepare;phase_=BootRecoveryPhase::consumed;return true;
 }
 bool permits_prepare(const BootIPCFrame& prepare)const{
  if(phase_==BootRecoveryPhase::idle)return true;
  if(phase_!=BootRecoveryPhase::consumed)return false;
  std::array<std::uint8_t,boot_ipc_bytes> a{},b{};
  return encode_boot_ipc(prepare,a.data(),a.size())&&encode_boot_ipc(prepared_,b.data(),b.size())&&a==b;
 }
 bool drop(const std::uint8_t* nonce,std::size_t size){
  if(!held_by(nonce,size)||(phase_!=BootRecoveryPhase::held&&phase_!=BootRecoveryPhase::consumed))return false;
  phase_=BootRecoveryPhase::failed;return true;
 }
 void fail(){if(phase_!=BootRecoveryPhase::idle)phase_=BootRecoveryPhase::failed;}
};
}
