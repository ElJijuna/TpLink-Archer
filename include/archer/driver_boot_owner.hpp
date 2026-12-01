#pragma once
#include "archer/driver_boot_boundary_ipc.hpp"
namespace archer {
enum class BootOwnerPhase {idle,bound,verified,committed,failed};
// All calls come from the authenticated, queue-confined native bridge. Hashes are
// claims from the trusted durable host, not independent filesystem attestation.
class DriverBootOwner {
 BootOwnerPhase phase_=BootOwnerPhase::idle;BootIPCFrame admission_{};std::uint64_t last_=0;
 bool identity(const BootIPCFrame& f)const{return f.registry==admission_.registry&&f.epoch==admission_.epoch&&f.instance==admission_.instance&&f.nonce==admission_.nonce;}
 bool command(const BootIPCFrame& f)const{return valid_boot_ipc(f)&&identity(f)&&f.request>last_;}
public:
 BootOwnerPhase phase()const{return phase_;}
 bool allows_boot_io(bool dispatcher_pumping)const{return phase_==BootOwnerPhase::idle||dispatcher_pumping;}
 bool owns(const std::uint8_t* nonce,std::size_t count)const{
  if(!nonce||count!=16||phase_==BootOwnerPhase::idle)return false;
  for(unsigned i=0;i<16;++i)if(nonce[i]!=admission_.nonce[i])return false;return true;
 }
 bool claim(const BootIPCFrame& request,const BootIPCFrame& live){
  if(phase_!=BootOwnerPhase::idle||request.kind!=BootIPCKind::prepare||!valid_boot_ipc(request)||
     request.generation==std::numeric_limits<std::uint64_t>::max()||live.kind!=BootIPCKind::hello||!valid_boot_ipc(live)||
     request.registry!=live.registry||request.epoch!=live.epoch||request.instance!=live.instance||request.nonce!=live.nonce)return false;
  admission_=request;last_=request.request;phase_=BootOwnerPhase::bound;return true;
 }
 bool boundary(const BootIPCFrame& query,const DriverBootBoundaryFacts& facts,BootBoundaryIPC& out){
  if((phase_!=BootOwnerPhase::bound&&phase_!=BootOwnerPhase::verified)||query.kind!=BootIPCKind::status||!command(query))return false;
  BootBoundaryIPC value{admission_,facts};value.identity.request=query.request;
  if(!valid_boot_boundary(value))return false;
  out=value;last_=query.request;phase_=BootOwnerPhase::verified;return true;
 }
 bool commit(const BootIPCFrame& request,DriverBootSequence& sequence){
  DriverBootBoundaryFacts facts;
  if(phase_!=BootOwnerPhase::verified||request.kind!=BootIPCKind::commit||!command(request)||request.lease!=admission_.lease||
     request.generation!=admission_.generation+1||request.digest==admission_.digest||!sequence.boundary(facts)||
     !valid_boot_boundary({admission_,facts}))return false;
  if(!sequence.commit({admission_.epoch,true,true,request.reserved,request.available}))return false;
  last_=request.request;phase_=BootOwnerPhase::committed;return true;
 }
 bool cancel(const BootIPCFrame& request){
  if((phase_!=BootOwnerPhase::bound&&phase_!=BootOwnerPhase::verified)||request.kind!=BootIPCKind::cancel||!command(request)||
     request.lease!=admission_.lease||request.generation!=admission_.generation)return false;
  last_=request.request;phase_=BootOwnerPhase::failed;return true;
 }
 bool drop(const std::uint8_t* nonce,std::size_t count){
  if(!owns(nonce,count)||(phase_!=BootOwnerPhase::bound&&phase_!=BootOwnerPhase::verified))return false;
  phase_=BootOwnerPhase::failed;return true;
 }
 void fail(){if(phase_==BootOwnerPhase::bound||phase_==BootOwnerPhase::verified)phase_=BootOwnerPhase::failed;}
};
}
