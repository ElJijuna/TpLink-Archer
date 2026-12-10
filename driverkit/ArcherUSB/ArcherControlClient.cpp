#include "ArcherControlClient.h"
#include "ArcherUSB.h"
#include "ClientIdentity.hpp"
#include "archer/driver_boot_boundary_ipc.hpp"
#include "archer/driver_boot_observation_ipc.hpp"
#include "archer/driver_boot_recovery_ipc.hpp"
#include <DriverKit/IOLib.h>
#include <DriverKit/IODispatchQueue.h>
#include <DriverKit/OSDictionary.h>
#include <DriverKit/OSArray.h>
#include <DriverKit/OSString.h>
#include <DriverKit/OSData.h>
#include <new>
struct ArcherControlClient_IVars {
 ArcherUSB* provider=nullptr;bool authorized=false,started=false,opened=false,ever_started=false;
 archer::BootIPCMetadataSession session;std::array<std::uint8_t,16> nonce{};
};
static bool authorized_client(ArcherControlClient* client){
 if(!archer_client_policy.configured())return false;
 OSDictionary* entitlements=nullptr;
 const auto copied=client->CopyClientEntitlements(&entitlements);
 if(copied||!entitlements){if(entitlements)entitlements->release();return false;}
 const auto* team=OSDynamicCast(OSString,entitlements->getObject("com.apple.developer.team-identifier"));
 const auto* app=OSDynamicCast(OSString,entitlements->getObject("com.apple.application-identifier"));
 const auto* access=OSDynamicCast(OSArray,entitlements->getObject("com.apple.developer.driverkit.userclient-access"));
 const auto* single=OSDynamicCast(OSString,entitlements->getObject("com.apple.developer.driverkit.userclient-access"));
 bool allowed=single&&single->isEqualTo("local.archer.control.driver");
 if(access)for(unsigned i=0;i<access->getCount();++i){
  const auto* entry=OSDynamicCast(OSString,access->getObject(i));
  if(entry&&entry->isEqualTo("local.archer.control.driver"))allowed=true;
 }
 const bool result=archer_client_policy.allows({team?team->getCStringNoCopy():nullptr,app?app->getCStringNoCopy():nullptr,allowed});
 entitlements->release();return result;
}
#define super IOUserClient
bool ArcherControlClient::init(){
 ivars=nullptr;if(!super::init())return false;auto* memory=IOMalloc(sizeof(ArcherControlClient_IVars));if(!memory)return false;
 ivars=new(memory) ArcherControlClient_IVars;return true;
}
void ArcherControlClient::free(){
 if(ivars){if(ivars->provider)ivars->provider->release();ivars->~ArcherControlClient_IVars();IOFree(ivars,sizeof(ArcherControlClient_IVars));ivars=nullptr;}super::free();
}
kern_return_t IMPL(ArcherControlClient,Start){
 if(!ivars||ivars->ever_started)return kIOReturnNotPermitted;
 auto* usb=OSDynamicCast(ArcherUSB,provider);if(!usb)return kIOReturnBadArgument;
 auto status=super::Start(provider,SUPERDISPATCH);if(status)return status;
 if(!authorized_client(this)){super::Stop(provider,SUPERDISPATCH);return kIOReturnNotPermitted;}
 IODispatchQueue* parent_queue=nullptr;
 status=usb->CopyDispatchQueue(kIOServiceDefaultQueueName,&parent_queue);
 if(!status&&!parent_queue)status=kIOReturnNotReady;
 if(!status)status=SetDispatchQueue(kIOServiceDefaultQueueName,parent_queue);
 if(!status)status=SetDispatchQueue(kIOUserClientQueueNameExternalMethod,parent_queue);
 if(parent_queue)parent_queue->release();
 if(status){super::Stop(provider,SUPERDISPATCH);return status;}
 read_random(ivars->nonce.data(),16);
 if(!archer::boot_nonzero(ivars->nonce.data(),16)){super::Stop(provider,SUPERDISPATCH);return kIOReturnNoResources;}
 usb->retain();ivars->provider=usb;ivars->authorized=true;ivars->started=true;ivars->ever_started=true;return 0;
}
kern_return_t IMPL(ArcherControlClient,Stop){
 if(!ivars||!ivars->started)return 0;ivars->authorized=false;ivars->session.close();
 if(ivars->provider)ivars->provider->DropIPCLease(ivars->nonce.data(),16);
 const auto status=super::Stop(provider,SUPERDISPATCH);ivars->started=false;
 if(ivars->provider){ivars->provider->release();ivars->provider=nullptr;}return status;
}
kern_return_t IMPL(ArcherControlClient,CopyClientMemoryForType){
 (void)type;if(options)*options=0;if(memory)*memory=nullptr;return kIOReturnUnsupported;
}
kern_return_t ArcherControlClient::ExternalMethod(std::uint64_t selector,IOUserClientMethodArguments* arguments,
 const IOUserClientMethodDispatch* dispatch,OSObject* target,void* reference){
 (void)dispatch;(void)target;(void)reference;
 if(!ivars||!ivars->authorized||!ivars->provider)return kIOReturnNotPermitted;
 if(!authorized_client(this)){ivars->authorized=false;ivars->session.close();ivars->provider->DropIPCLease(ivars->nonce.data(),16);return kIOReturnNotPermitted;}
 if(selector>8||(selector>=2&&selector<=5&&!archer_boot_commands_enabled)||(selector==6&&!archer_boot_observation_enabled)||
    (selector>=7&&!archer_boot_recovery_enabled)||(selector==8&&!archer_boot_commands_enabled))return kIOReturnUnsupported;
 const auto maximum=selector==7?archer::recovery_receipt_bytes:selector==8?archer::recovery_activate_bytes:selector==3?archer::boot_boundary_bytes:selector==6?archer::boot_observation_bytes:archer::boot_ipc_bytes;
 if(!arguments||arguments->version!=kIOUserClientMethodArgumentsCurrentVersion||arguments->completion||
    arguments->scalarInputCount||arguments->scalarOutputCount||arguments->structureInputDescriptor||
    arguments->structureOutputDescriptor||arguments->structureOutputMaximumSize!=maximum)return kIOReturnBadArgument;
 const auto input_size=arguments->structureInput?arguments->structureInput->getLength():0;
 const auto expected_input=selector==7?archer::recovery_reserve_bytes:selector==8?archer::recovery_activate_bytes:selector?archer::boot_ipc_bytes:0;
 if(input_size!=expected_input)return kIOReturnBadArgument;
 IODispatchQueue* queue=nullptr;auto status=ivars->provider->CopyDispatchQueue(kIOServiceDefaultQueueName,&queue);
 if(status||!queue){if(queue)queue->release();return status?status:kIOReturnNotReady;}
 std::uint64_t registry=0,epoch=0;std::array<std::uint8_t,16> instance{};kern_return_t copied=0;
 auto* usb=ivars->provider;
 if(!queue->OnQueue()){queue->release();return kIOReturnNotPermitted;}
 copied=usb->CopyIPCBinding(&registry,&epoch,instance.data(),16);
 queue->release();if(copied){ivars->session.close();return copied;}
 archer::BootIPCFrame hello;hello.registry=registry;hello.epoch=epoch;hello.instance=instance;hello.nonce=ivars->nonce;
 if(!ivars->opened){if(selector||!ivars->session.open(hello,true))return kIOReturnNotReady;ivars->opened=true;}
 archer::BootIPCFrame existing;if(!ivars->session.hello(existing)||existing.registry!=registry||existing.epoch!=epoch||existing.instance!=instance){ivars->session.close();return kIOReturnNotReady;}
 std::array<std::uint8_t,archer::boot_ipc_bytes> bytes{};
 archer::BootIPCFrame request;
 archer::BootRecoveryReserveIPC recovery_request;archer::BootRecoveryActivateIPC recovery_activate;
 if(!selector){if(!archer::encode_boot_ipc(existing,bytes.data(),bytes.size()))return kIOReturnError;}
 else{
  const auto* input=static_cast<const std::uint8_t*>(arguments->structureInput->getBytesNoCopy());
  if(selector==7){if(!archer::decode_recovery_reserve(input,input_size,recovery_request))return kIOReturnBadArgument;request=recovery_request.query;}
  else if(selector==8){if(!archer::decode_recovery_activate(input,input_size,recovery_activate))return kIOReturnBadArgument;request=recovery_activate.prepare;}
  else if(!archer::decode_boot_ipc(input,input_size,request))return kIOReturnBadArgument;
  const auto expected=(selector==1||selector==3||selector==6||selector==7)?archer::BootIPCKind::status:(selector==2||selector==8)?archer::BootIPCKind::prepare:selector==4?archer::BootIPCKind::commit:archer::BootIPCKind::cancel;
  if(request.kind!=expected||!ivars->session.can_accept(request))return kIOReturnNotPermitted;
  if(!archer::encode_boot_ipc(request,bytes.data(),bytes.size()))return kIOReturnBadArgument;
 }
 auto* output=selector==8?OSData::withBytes(arguments->structureInput->getBytesNoCopy(),input_size):OSData::withBytes(bytes.data(),bytes.size());if(!output)return kIOReturnNoMemory;
 if(selector&&!ivars->session.accept(request)){output->release();return kIOReturnNotPermitted;}
 if(selector>=2){
  if(selector==3){
   std::array<std::uint8_t,archer::boot_boundary_bytes> report{};
   status=usb->CopyIPCLeaseBoundary(bytes.data(),std::uint32_t(archer::boot_ipc_bytes),ivars->nonce.data(),16,report.data(),archer::boot_boundary_bytes);
   if(status==kIOReturnNotReady){arguments->structureOutput=output;return 0;} // Echo = still running, counter consumed.
   if(!status){
    auto* boundary=OSData::withBytes(report.data(),report.size());
    if(boundary){output->release();output=boundary;}else status=kIOReturnNoMemory;
   }
  }else if(selector==6){
   std::array<std::uint8_t,archer::boot_observation_bytes> report{};
   status=usb->CopyIPCControls(bytes.data(),archer::boot_ipc_bytes,ivars->nonce.data(),16,report.data(),report.size());
   if(!status){auto* observed=OSData::withBytes(report.data(),report.size());if(observed){output->release();output=observed;}else status=kIOReturnNoMemory;}
  }else if(selector==7){
   std::array<std::uint8_t,archer::boot_recovery_prior_bytes> prior{};
   archer::BootRecoveryReceiptIPC receipt;receipt.reservation=recovery_request;
   if(!archer::encode_recovery_prior(recovery_request.prior,prior.data(),prior.size()))status=kIOReturnBadArgument;
   else status=usb->ReserveBootRecovery(bytes.data(),bytes.size(),ivars->nonce.data(),16,prior.data(),prior.size(),receipt.ticket.data(),receipt.ticket.size());
   if(!status){
    std::array<std::uint8_t,archer::recovery_receipt_bytes> wire{};
    if(!archer::encode_recovery_receipt(receipt,wire.data(),wire.size()))status=kIOReturnError;
    else {auto* encoded=OSData::withBytes(wire.data(),wire.size());if(encoded){output->release();output=encoded;}else status=kIOReturnNoMemory;}
   }
  }else if(selector==8)status=usb->ActivateBootRecovery(bytes.data(),bytes.size(),ivars->nonce.data(),16,recovery_activate.ticket.data(),recovery_activate.ticket.size());
  else status=usb->ApplyIPCLease(std::uint32_t(selector),bytes.data(),std::uint32_t(archer::boot_ipc_bytes),ivars->nonce.data(),16);
  if(status){
   output->release();ivars->authorized=false;ivars->session.close();usb->DropIPCLease(ivars->nonce.data(),16);return status;
  }
 }
 arguments->structureOutput=output;return 0;
}
