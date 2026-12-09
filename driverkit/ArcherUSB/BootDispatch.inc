// Local-only, dormant until a future durable owner begins ivars->boot.
// All calls and callbacks run on Default. No admission/fence proof is synthesized.
static std::uint64_t boot_absolute_us(std::uint64_t ticks,bool round_up=false){
 mach_timebase_info_data_t base{};
 if(!ticks||mach_timebase_info(&base)||!base.denom)return 0;
 const unsigned __int128 scaled=static_cast<unsigned __int128>(ticks)*base.numer;
 const unsigned __int128 denominator=static_cast<unsigned __int128>(base.denom)*1000;
 const unsigned __int128 us=scaled/denominator+(round_up&&scaled%denominator?1:0);
 return us>std::numeric_limits<std::uint64_t>::max()?0:std::uint64_t(us);
}
struct NativeBootBackend {
 ArcherUSB* owner;USBTransport& transport;BootNativeState& native;
 std::uint64_t now_us()const{return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000;}
 std::int32_t read(unsigned address,unsigned width,std::uint32_t& value){return owner->ReadRegister(address,width,&value);}
 std::int32_t write(unsigned address,unsigned width,std::uint32_t value){return owner->WriteRegister(address,width,value);}
 archer::DriverBootBulkSubmission submit_bulk(const archer::DriverFirmwareAction& action){
  native.ticket=0;native.result=0;native.actual=0;native.result_known=false;
  const auto status=owner->SubmitBulk(action.endpoint,action.frame.data,action.frame.size,2000,&native.ticket);
  if(status){native.result=status;native.result_known=true;}
  return {status,native.ticket};
 }
 archer::DriverBootBulkReceipt retired_bulk(std::uint64_t ticket){
  if(!ticket||ticket!=native.ticket)return {};
  const auto index=transport.state.index(ticket);const auto* slot=transport.state.slot(index);
  if(slot){
   if(slot->phase==archer::TransferPhase::complete){
    if(!native.result_known){
     native.result=slot->status;native.actual=slot->actual;
     if(slot->kind==archer::TransferKind::short_write)native.result=kIOReturnUnderrun;
     if(slot->kind==archer::TransferKind::overrun)native.result=kIOReturnOverrun;
     native.result_known=true;
    }
    const auto status=owner->ReleaseBulk(ticket);
    if(status){transport.fault=status;transport.state.stop();}
   }
   return {}; // Complete is not retired. OSAction::Cancel must acknowledge.
  }
  if(!native.result_known)return {}; // Absence alone is not a terminal receipt.
  return {true,native.result,native.actual};
 }
 void cancel_bulk(std::uint64_t ticket){
  const auto index=transport.state.index(ticket);const auto* slot=transport.state.slot(index);
  if(!slot)return;
  native.result=kIOReturnAborted;native.actual=0;native.result_known=true;
  if(slot->phase==archer::TransferPhase::pending){
   unsigned pipe=archer::service_endpoints.size();
   for(unsigned i=0;i<archer::service_endpoints.size();++i)if(archer::service_endpoints[i]==slot->endpoint)pipe=i;
   if(pipe==archer::service_endpoints.size()){transport.fault=kIOReturnBadArgument;transport.state.stop();return;}
   const auto status=transport.backend->abort_pipe(pipe);
   if(status){transport.fault=status;transport.state.stop();return;}
  }
  transport.cancel_slot(index);
 }
 archer::DriverBootBulkSubmission submit_rx(std::uint8_t endpoint,unsigned timeout_ms){
  const unsigned lane=endpoint==0x84?0:1;auto& result=native.rx_results[lane];result={};
  const auto status=owner->SubmitBulk(endpoint,nullptr,16384,timeout_ms,&result.ticket);
  if(status){result.status=status;result.known=true;}
  return {status,result.ticket};
 }
 NativeRXResult* rx_result(std::uint64_t ticket){
  for(auto& r:native.rx_results)if(ticket&&r.ticket==ticket)return &r;return nullptr;
 }
 archer::DriverRXReceipt retired_rx(std::uint64_t ticket){
  auto* result=rx_result(ticket);if(!result)return {};
  const auto index=transport.state.index(ticket);const auto* slot=transport.state.slot(index);
  if(slot){
   if(slot->phase==archer::TransferPhase::complete){
    if(!result->known){
     const auto& request=transport.requests[index];
     result->start=boot_absolute_us(request.submitted_ticks,true);result->end=boot_absolute_us(request.completed_ticks);
     result->actual=request.raw_actual;result->timed_out=slot->status==kIOReturnTimeout;
     result->status=result->timed_out?0:slot->status;
     if(!result->start||!result->end)result->status=kIOReturnBadArgument;
     if(slot->kind==archer::TransferKind::overrun)result->status=kIOReturnOverrun;
     result->known=true;
    }
    const auto status=owner->ReleaseBulk(ticket);
    if(status){transport.fault=status;transport.state.stop();}
   }
   return {};
  }
  if(!result->known)return {};
  return {true,result->status,result->actual,result->timed_out,result->start,result->end};
 }
 void cancel_rx(std::uint64_t ticket){
  auto* result=rx_result(ticket);if(!result)return;
  result->known=true;result->status=kIOReturnAborted;result->actual=0;result->timed_out=false;
  const auto index=transport.state.index(ticket);const auto* slot=transport.state.slot(index);if(!slot)return;
  if(slot->phase==archer::TransferPhase::pending){
   const auto pipe=slot->endpoint==0x84?0u:1u;
   const auto status=transport.backend->abort_pipe(pipe);
   if(status){transport.fault=status;transport.state.stop();return;}
  }
  transport.cancel_slot(index);
 }
 std::int32_t wake_at(std::uint64_t due_us){
  if(native.timer_stopping||native.timer_fault)return native.timer_fault?native.timer_fault:kIOReturnAborted;
  if(!native.timer){
   auto status=IOTimerDispatchSource::Create(transport.queue,&native.timer);
   if(!status&&!native.timer)status=kIOReturnNoMemory;
   if(!status)status=owner->CreateActionBootTimerFired(0,&native.timer_action);
   if(!status&&!native.timer_action)status=kIOReturnNoMemory;
   if(!status)status=native.timer->SetHandler(native.timer_action);
   if(!status)status=native.timer->SetEnableWithCompletion(true,nullptr);
   if(status){native.timer_fault=status;return status;}
  }
  if(due_us>std::numeric_limits<std::uint64_t>::max()/1000)return kIOReturnBadArgument;
  const auto status=native.timer->WakeAtTime(kIOTimerClockUptimeRaw,due_us*1000,0);
  if(status)native.timer_fault=status;return status;
 }
};
void ArcherUSB::BootPump(){
 if(!ivars)return;auto& t=ivars->transport;auto& n=ivars->boot_native;
 if(!t.on_queue()||ivars->stop_requested||n.pumping)return;
 const auto phase=ivars->boot.phase();
 if(phase==archer::DriverBootPhase::failed){ivars->boot_owner.fail();ivars->recovery.fail();return;}
 if(phase==archer::DriverBootPhase::idle||phase==archer::DriverBootPhase::complete)return;
 TransportCallHold hold(this,t.active_calls);n.pumping=true;
 NativeBootBackend backend{this,t,n};auto result=n.dispatcher.pump(ivars->boot,backend);
 if(ivars->boot.phase()==archer::DriverBootPhase::await_drain){
  if(!n.rx.begun()&&!n.rx.begin(ivars->boot.epoch(),backend.now_us()))result=archer::DriverBootDispatchResult::quarantined;
  else{
   if(ivars->boot.error()==archer::DriverBootError::cancelled)n.rx.cancel();
   result=n.rx.pump(backend);
   unsigned cancelling=0;for(const auto& request:t.requests)cancelling+=request.cancelling;
   archer::DriverBootDrainProof proof;
   const auto accepted_at=backend.now_us();
   if(n.rx.proof(accepted_at,t.state.active(),cancelling,t.control_busy,proof)&&ivars->boot.accept_drain(proof,accepted_at,n.rx.quiet_age_us(accepted_at)))result=archer::DriverBootDispatchResult::again;
  }
 }
 n.pumping=false;
 if(result==archer::DriverBootDispatchResult::quarantined){t.fault=kIOReturnNotPermitted;t.state.stop();ivars->boot.abandon();return;}
 if(result==archer::DriverBootDispatchResult::again&&!n.queued){
  n.queued=true;retain();t.queue->DispatchAsync(^{
   if(ivars){ivars->boot_native.queued=false;BootPump();FinishStopIfReady();}release();
  });
 }
 // await_commit still stops: no durable receipt is synthesized. RX never copies/parses payloads.
}
void ArcherUSB::CancelBootDispatch(){
 if(!ivars||!ivars->transport.on_queue()||ivars->stop_requested)return;
 TransportCallHold hold(this,ivars->transport.active_calls);
 NativeBootBackend backend{this,ivars->transport,ivars->boot_native};
 ivars->boot_native.dispatcher.cancel(ivars->boot,backend);BootPump();
}
void IMPL(ArcherUSB,BootTimerFired){
 (void)time;
 if(!ivars||!action)return;auto& t=ivars->transport;
 if(!t.on_queue()){
  if(!t.queue)return;retain();action->retain();
  t.queue->DispatchAsync(^{BootTimerFired_Impl(action,time);action->release();release();});return;
 }
 if(action!=ivars->boot_native.timer_action||ivars->boot_native.timer_stopping)return;
 BootPump();
}
void ArcherUSB::StopBootDispatch(){
 if(!ivars)return;auto& n=ivars->boot_native;
 ivars->boot_owner.fail();ivars->recovery.fail();n.rx.abandon();n.dispatcher.abandon(ivars->boot);
 if(n.timer_stopping||(!n.timer&&!n.timer_action))return;
 n.timer_stopping=true;n.timer_held=true;retain();
 auto* queue=ivars->transport.queue;
 if(n.timer){
  const auto status=n.timer->Cancel(^{queue->DispatchAsync(^{BootTimerSourceCancelled();});});
  if(status)n.timer_fault=status; // Quarantine until a real source-cancellation acknowledgement.
 }else BootTimerSourceCancelled();
}
void ArcherUSB::BootTimerSourceCancelled(){
 if(!ivars||!ivars->transport.on_queue())return;auto& n=ivars->boot_native;
 if(!n.timer_held||!n.timer_stopping)return;
 if(n.timer){n.timer->release();n.timer=nullptr;}
 if(n.timer_action){
  auto* queue=ivars->transport.queue;
  const auto status=n.timer_action->Cancel(^{queue->DispatchAsync(^{BootTimerActionCancelled();});});
  if(status)n.timer_fault=status;
 }else BootTimerActionCancelled();
}
void ArcherUSB::BootTimerActionCancelled(){
 if(!ivars||!ivars->transport.on_queue())return;auto& n=ivars->boot_native;
 if(!n.timer_held||n.timer)return;
 if(n.timer_action){n.timer_action->release();n.timer_action=nullptr;}
 n.timer_held=false;FinishStopIfReady();release();
}
