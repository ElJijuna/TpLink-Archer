// In-process bridge only. The user client supplies its own nonce after OS
// authorization; no ownership or live-binding facts are accepted from the wire.
#include "archer/driver_boot_observation_ipc.hpp"
static kern_return_t lease_live(ArcherUSB* service,const std::uint8_t* bytes,unsigned length,
 const std::uint8_t* nonce,unsigned nonce_length,archer::BootIPCFrame& request,archer::BootIPCFrame& live){
 if(!nonce||nonce_length!=16||!archer::decode_boot_ipc(bytes,length,request))return kIOReturnBadArgument;
 auto status=service->CopyIPCBinding(&live.registry,&live.epoch,live.instance.data(),16);if(status)return status;
 std::copy(nonce,nonce+16,live.nonce.begin());
 if(!archer::valid_boot_ipc(live)||request.registry!=live.registry||request.epoch!=live.epoch||request.instance!=live.instance||request.nonce!=live.nonce)return kIOReturnNotPermitted;
 return 0;
}
kern_return_t ArcherUSB::ApplyIPCLease(std::uint32_t selector,const std::uint8_t* bytes,std::uint32_t length,const std::uint8_t* nonce,std::uint32_t nonce_length){
 if(!archer_boot_commands_enabled)return kIOReturnUnsupported;
 if(!ivars||!ivars->transport.on_queue()||ivars->stop_requested)return kIOReturnNotReady;
 archer::BootIPCFrame request,live;auto status=lease_live(this,bytes,length,nonce,nonce_length,request,live);if(status)return status;
 auto& t=ivars->transport;auto& owner=ivars->boot_owner;
 if(selector==2){
  if(!ivars->recovery.permits_prepare(request))return kIOReturnNotPermitted;
  if(t.state.active()||t.has_actions()||t.control_busy||ivars->boot_native.pumping||ivars->boot_native.queued||ivars->boot.phase()!=archer::DriverBootPhase::idle)return kIOReturnBusy;
  if(!owner.claim(request,live)){ivars->recovery.fail();return kIOReturnNotPermitted;}
  // A hash is the authorized host's durable DIRTY receipt; DriverKit has no file access.
  if(!archer::driverkit::start_bound_boot(ivars->boot,{live.epoch,ivars->lifecycle.accepts_io(),true,0},clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000)){
   owner.fail();ivars->recovery.fail();return kIOReturnNotReady;
  }
  BootPump();return 0;
 }
 if(selector==4){
  if(t.state.active()||t.control_busy||t.has_actions())return kIOReturnBusy;
  return owner.commit(request,ivars->boot)?0:kIOReturnNotPermitted;
 }
 if(selector==5){
  if(!owner.cancel(request))return kIOReturnNotPermitted;
  CancelBootDispatch();return 0; // Acknowledges cancellation, never restoration/CLEAN.
 }
 return kIOReturnUnsupported;
}
kern_return_t ArcherUSB::CopyIPCLeaseBoundary(const std::uint8_t* bytes,std::uint32_t length,const std::uint8_t* nonce,std::uint32_t nonce_length,std::uint8_t* output,std::uint32_t capacity){
 if(!archer_boot_commands_enabled)return kIOReturnUnsupported;
 if(!ivars||!output||capacity!=archer::boot_boundary_bytes)return kIOReturnBadArgument;
 archer::BootIPCFrame query,live;auto status=lease_live(this,bytes,length,nonce,nonce_length,query,live);if(status)return status;
 auto& t=ivars->transport;auto& owner=ivars->boot_owner;
 if(!owner.owns(nonce,nonce_length))return kIOReturnNotPermitted;
 if(owner.phase()==archer::BootOwnerPhase::failed||ivars->boot.phase()==archer::DriverBootPhase::failed)return kIOReturnAborted;
 if(owner.phase()==archer::BootOwnerPhase::committed)return kIOReturnNotPermitted;
 if(t.state.active()||t.control_busy||t.has_actions())return kIOReturnNotReady;
 archer::DriverBootBoundaryFacts facts;if(!ivars->boot.boundary(facts))return kIOReturnNotReady;
 archer::BootBoundaryIPC report;
 if(!owner.boundary(query,facts,report))return kIOReturnNotPermitted;
 return archer::encode_boot_boundary(report,output,capacity)?0:kIOReturnError;
}
void ArcherUSB::DropIPCLease(const std::uint8_t* nonce,std::uint32_t length){
 if(!ivars||!ivars->transport.on_queue()||ivars->stop_requested)return;
 ivars->recovery.drop(nonce,length);
 if(ivars->boot_owner.drop(nonce,length))CancelBootDispatch();
}
static bool recovery_quiescent(const ArcherUSB_IVars* value){
 const auto& t=value->transport;
 return !value->stop_requested&&t.on_queue()&&!t.state.active()&&!t.has_actions()&&!t.control_busy&&!t.active_calls&&
  value->boot_owner.phase()==archer::BootOwnerPhase::idle&&value->boot.phase()==archer::DriverBootPhase::idle&&
  !value->boot_native.pumping&&!value->boot_native.queued;
}
kern_return_t ArcherUSB::ReserveBootRecovery(const std::uint8_t* bytes,std::uint32_t length,const std::uint8_t* nonce,std::uint32_t nonce_length,
 const std::uint8_t* previous,std::uint32_t previous_length,std::uint8_t* ticket,std::uint32_t capacity){
 if(!archer_boot_recovery_enabled)return kIOReturnUnsupported;
 if(!ivars||!ticket||capacity!=16)return kIOReturnBadArgument;
 archer::BootIPCFrame query,live;auto status=lease_live(this,bytes,length,nonce,nonce_length,query,live);if(status)return status;
 archer::BootRecoveryPrior prior;
 if(query.kind!=archer::BootIPCKind::status||!archer::decode_recovery_prior(previous,previous_length,prior))return kIOReturnBadArgument;
 if(!recovery_quiescent(ivars)||ivars->recovery.phase()!=archer::BootRecoveryPhase::idle)return kIOReturnBusy;
 std::array<std::uint32_t,6> controls{};std::uint32_t classification=0;
 const auto started=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;
 status=ReadBootControls(controls.data(),6,&classification);if(status)return status;
 const auto finished=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;
 archer::BootIPCFrame after;status=lease_live(this,bytes,length,nonce,nonce_length,query,after);if(status)return status;
 std::array<std::uint8_t,16> random{};read_random(random.data(),random.size());
 const auto now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;
 if(!ivars->recovery.reserve(query,after,prior,controls,started,finished,now,random,recovery_quiescent(ivars)))return kIOReturnNotReady;
 std::copy(random.begin(),random.end(),ticket);return 0;
}
kern_return_t ArcherUSB::ActivateBootRecovery(const std::uint8_t* bytes,std::uint32_t length,const std::uint8_t* nonce,std::uint32_t nonce_length,
 const std::uint8_t* ticket,std::uint32_t ticket_length){
 if(!archer_boot_recovery_enabled||!archer_boot_commands_enabled)return kIOReturnUnsupported;
 if(!ivars||!recovery_quiescent(ivars))return kIOReturnBusy;
 archer::BootIPCFrame request,live;auto status=lease_live(this,bytes,length,nonce,nonce_length,request,live);if(status)return status;
 const auto now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;
 if(!ivars->recovery.consume(request,ticket,ticket_length,now))return kIOReturnNotPermitted;
 status=ApplyIPCLease(2,bytes,length,nonce,nonce_length);if(status)ivars->recovery.fail();return status;
}
kern_return_t ArcherUSB::CopyIPCControls(const std::uint8_t* bytes,std::uint32_t length,const std::uint8_t* nonce,std::uint32_t nonce_length,std::uint8_t* output,std::uint32_t capacity){
 if(!archer_boot_observation_enabled)return kIOReturnUnsupported;
 if(!ivars||!output||capacity!=archer::boot_observation_bytes)return kIOReturnBadArgument;
 archer::BootObservationIPC report;archer::BootIPCFrame live;
 auto status=lease_live(this,bytes,length,nonce,nonce_length,report.identity,live);if(status)return status;
 if(report.identity.kind!=archer::BootIPCKind::status)return kIOReturnBadArgument;
 const auto& t=ivars->transport;
 if(t.state.active()||t.control_busy||t.has_actions()||ivars->boot_owner.phase()!=archer::BootOwnerPhase::idle||
    ivars->boot.phase()!=archer::DriverBootPhase::idle||ivars->boot_native.pumping||ivars->boot_native.queued)return kIOReturnBusy;
 const auto started=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;
 std::uint32_t classification=0;
 status=ReadBootControls(report.controls.data(),6,&classification);if(status)return status;
 const auto finished=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;
 if(finished<started||finished-started>1500000)return kIOReturnTimeout;
 archer::BootIPCFrame after;
 status=lease_live(this,bytes,length,nonce,nonce_length,report.identity,after);if(status)return status;
 report.classification=archer::DriverBootControls(classification);report.elapsed_us=finished-started;
 return archer::encode_boot_observation(report,output,capacity)?0:kIOReturnError;
}
