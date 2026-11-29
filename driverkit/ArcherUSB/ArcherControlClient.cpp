#include "ArcherControlClient.h"
#include "ArcherUSB.h"
#include "ClientIdentity.hpp"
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
 read_random(ivars->nonce.data(),ivars->nonce.size());
 if(!archer::boot_nonzero(ivars->nonce.data(),ivars->nonce.size())){super::Stop(provider,SUPERDISPATCH);return kIOReturnNoResources;}
 usb->retain();ivars->provider=usb;ivars->authorized=true;ivars->started=true;ivars->ever_started=true;return 0;
}
kern_return_t IMPL(ArcherControlClient,Stop){
 if(!ivars||!ivars->started)return 0;ivars->authorized=false;ivars->session.close();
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
 if(!authorized_client(this)){ivars->authorized=false;ivars->session.close();return kIOReturnNotPermitted;}
 if(selector>1)return kIOReturnUnsupported; // No begin/reset/lease/commit/cancel selectors.
 if(!arguments||arguments->version!=kIOUserClientMethodArgumentsCurrentVersion||arguments->completion||
    arguments->scalarInputCount||arguments->scalarOutputCount||arguments->structureInputDescriptor||
    arguments->structureOutputDescriptor||arguments->structureOutputMaximumSize!=archer::boot_ipc_bytes)return kIOReturnBadArgument;
 const auto input_size=arguments->structureInput?arguments->structureInput->getLength():0;
 if(input_size!=(selector?archer::boot_ipc_bytes:0))return kIOReturnBadArgument;
 IODispatchQueue* queue=nullptr;auto status=ivars->provider->CopyDispatchQueue(kIOServiceDefaultQueueName,&queue);
 if(status||!queue){if(queue)queue->release();return status?status:kIOReturnNotReady;}
 std::uint64_t registry=0,epoch=0;std::array<std::uint8_t,16> instance{};kern_return_t copied=0;
 auto* usb=ivars->provider;
 if(!queue->OnQueue()){queue->release();return kIOReturnNotPermitted;}
 copied=usb->CopyIPCBinding(&registry,&epoch,instance.data(),instance.size());
 queue->release();if(copied){ivars->session.close();return copied;}
 archer::BootIPCFrame hello;hello.registry=registry;hello.epoch=epoch;hello.instance=instance;hello.nonce=ivars->nonce;
 if(!ivars->opened){if(selector||!ivars->session.open(hello,true))return kIOReturnNotReady;ivars->opened=true;}
 archer::BootIPCFrame existing;if(!ivars->session.hello(existing)||existing.registry!=registry||existing.epoch!=epoch||existing.instance!=instance){ivars->session.close();return kIOReturnNotReady;}
 std::array<std::uint8_t,archer::boot_ipc_bytes> bytes{};
 if(!selector){if(!archer::encode_boot_ipc(existing,bytes.data(),bytes.size()))return kIOReturnError;}
 else{
  archer::BootIPCFrame request;
  if(!archer::decode_boot_ipc(static_cast<const std::uint8_t*>(arguments->structureInput->getBytesNoCopy()),input_size,request))return kIOReturnBadArgument;
  if(!archer::encode_boot_ipc(request,bytes.data(),bytes.size()))return kIOReturnBadArgument;
 }
 auto* output=OSData::withBytes(bytes.data(),bytes.size());if(!output)return kIOReturnNoMemory;
 if(selector){
  archer::BootIPCFrame request,reply;
  if(!archer::decode_boot_ipc(bytes.data(),bytes.size(),request)||!ivars->session.status(request,reply)){output->release();return kIOReturnNotPermitted;}
 }
 arguments->structureOutput=output;return 0;
}
