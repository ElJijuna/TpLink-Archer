#pragma once
#include <array>
#include <cstdint>
#include <cstddef>
#include <limits>
namespace archer {
inline constexpr std::size_t boot_ipc_bytes=136;
enum class BootIPCKind:std::uint16_t {hello=1,status=2,prepare=3,commit=4,cancel=5};
struct BootIPCFrame {
 BootIPCKind kind=BootIPCKind::hello;std::uint64_t request=0,registry=0,epoch=0;
 std::array<std::uint8_t,16> instance{},nonce{},lease{};std::uint64_t generation=0;
 std::uint32_t reserved=0,available=0;std::array<std::uint8_t,32> digest{};
};
inline bool boot_nonzero(const std::uint8_t* bytes,std::size_t n){std::uint8_t value=0;for(std::size_t i=0;i<n;++i)value|=bytes[i];return value!=0;}
inline std::uint64_t boot_get_le(const std::uint8_t* p,unsigned n){std::uint64_t v=0;for(unsigned i=0;i<n;++i)v|=std::uint64_t(p[i])<<(8*i);return v;}
inline void boot_put_le(std::uint8_t* p,std::uint64_t v,unsigned n){for(unsigned i=0;i<n;++i)p[i]=std::uint8_t(v>>(8*i));}
inline bool boot_ipc_metadata(const BootIPCFrame& f){return !boot_nonzero(f.lease.data(),16)&&!f.generation&&!f.reserved&&!f.available&&!boot_nonzero(f.digest.data(),32);}
inline bool valid_boot_ipc(const BootIPCFrame& f){
 if(!f.registry||!f.epoch||!boot_nonzero(f.instance.data(),16)||!boot_nonzero(f.nonce.data(),16))return false;
 switch(f.kind){
  case BootIPCKind::hello:return !f.request&&boot_ipc_metadata(f);
  case BootIPCKind::status:return f.request&&boot_ipc_metadata(f);
  case BootIPCKind::prepare:return f.request&&boot_nonzero(f.lease.data(),16)&&f.generation&&!f.reserved&&!f.available&&boot_nonzero(f.digest.data(),32);
  case BootIPCKind::commit:return f.request&&boot_nonzero(f.lease.data(),16)&&f.generation&&f.reserved==2&&f.available==254&&boot_nonzero(f.digest.data(),32);
  case BootIPCKind::cancel:return f.request&&boot_nonzero(f.lease.data(),16)&&f.generation&&!f.reserved&&!f.available&&!boot_nonzero(f.digest.data(),32);
 }return false;
}
inline bool encode_boot_ipc(const BootIPCFrame& f,std::uint8_t* out,std::size_t size){
 if(!out||size!=boot_ipc_bytes||!valid_boot_ipc(f))return false;
 const std::uint8_t magic[8]={'A','R','C','H','I','P','C','1'};
 for(unsigned i=0;i<8;++i)out[i]=magic[i];
 boot_put_le(out+8,1,2);boot_put_le(out+10,std::uint16_t(f.kind),2);boot_put_le(out+12,size,4);
 boot_put_le(out+16,f.request,8);boot_put_le(out+24,f.registry,8);boot_put_le(out+32,f.epoch,8);
 for(unsigned i=0;i<16;++i){out[40+i]=f.instance[i];out[56+i]=f.nonce[i];out[72+i]=f.lease[i];}
 boot_put_le(out+88,f.generation,8);boot_put_le(out+96,f.reserved,4);boot_put_le(out+100,f.available,4);
 for(unsigned i=0;i<32;++i)out[104+i]=f.digest[i];return true;
}
inline bool decode_boot_ipc(const std::uint8_t* in,std::size_t size,BootIPCFrame& out){
 if(!in||size!=boot_ipc_bytes)return false;
 const std::uint8_t magic[8]={'A','R','C','H','I','P','C','1'};
 for(unsigned i=0;i<8;++i)if(in[i]!=magic[i])return false;
 if(boot_get_le(in+8,2)!=1||boot_get_le(in+12,4)!=size)return false;
 BootIPCFrame f;f.kind=BootIPCKind(boot_get_le(in+10,2));f.request=boot_get_le(in+16,8);f.registry=boot_get_le(in+24,8);f.epoch=boot_get_le(in+32,8);
 for(unsigned i=0;i<16;++i){f.instance[i]=in[40+i];f.nonce[i]=in[56+i];f.lease[i]=in[72+i];}
 f.generation=boot_get_le(in+88,8);f.reserved=std::uint32_t(boot_get_le(in+96,4));f.available=std::uint32_t(boot_get_le(in+100,4));
 for(unsigned i=0;i<32;++i)f.digest[i]=in[104+i];
 if(!valid_boot_ipc(f))return false;out=f;return true;
}
// Authorization is decided from OS-supplied entitlements, never from this frame.
// Metadata-only gate: write/lease selectors remain unsupported in the native endpoint.
class BootIPCMetadataSession {
 BootIPCFrame hello_{};std::uint64_t next_=1;bool active_=false,spent_=false;
public:
 bool open(BootIPCFrame hello,bool os_authorized){
  if(spent_||!os_authorized||hello.kind!=BootIPCKind::hello||!valid_boot_ipc(hello))return false;
  hello_=hello;active_=true;spent_=true;return true;
 }
 void close(){active_=false;hello_={};next_=0;}
 bool hello(BootIPCFrame& out)const{if(!active_)return false;out=hello_;return true;}
 bool can_accept(const BootIPCFrame& request)const{
  return active_&&next_&&valid_boot_ipc(request)&&request.kind!=BootIPCKind::hello&&request.request==next_&&
    request.registry==hello_.registry&&request.epoch==hello_.epoch&&request.instance==hello_.instance&&request.nonce==hello_.nonce;
 }
 bool accept(const BootIPCFrame& request){
  if(!can_accept(request))return false;next_=next_==std::numeric_limits<std::uint64_t>::max()?0:next_+1;return true;
 }
 bool status(const BootIPCFrame& request,BootIPCFrame& reply){
  if(request.kind!=BootIPCKind::status||!accept(request))return false;reply=request;return true;
 }

};
struct BootClientIdentity {const char* team=nullptr;const char* application=nullptr;bool driver_access=false;};
inline bool boot_string_equal(const char* a,const char* b){if(!a||!b)return false;for(unsigned i=0;i<256;++i){if(a[i]!=b[i])return false;if(!a[i])return true;}return false;}
struct BootClientPolicy {
 const char* team="";const char* application="";
 bool configured()const{
  if(!team||!application)return false;
  for(unsigned i=0;i<10;++i)if(!((team[i]>='A'&&team[i]<='Z')||(team[i]>='0'&&team[i]<='9')))return false;
  if(team[10])return false;
  unsigned dot=0;
  for(unsigned i=0;i<256;++i){const char c=application[i];if(!c)return i>10&&dot>=2;if(c=='*'||c==' '||c=='/')return false;if(c=='.')++dot;}
  return false;
 }
 bool allows(BootClientIdentity caller)const{return configured()&&caller.driver_access&&boot_string_equal(team,caller.team)&&boot_string_equal(application,caller.application);}
};
}
