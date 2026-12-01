#pragma once
#include "archer/driver_boot_ipc.hpp"
#include "archer/driver_boot_sequence.hpp"
namespace archer {
inline constexpr unsigned boot_boundary_bytes=192,boot_boundary_kind=6;
struct BootBoundaryIPC {BootIPCFrame identity{};DriverBootBoundaryFacts facts{};};
inline bool valid_boot_boundary(const BootBoundaryIPC& f){
 const auto& b=f.facts;const auto& d=b.drain;
 return f.identity.kind==BootIPCKind::prepare&&valid_boot_ipc(f.identity)&&b.cold_verified&&b.windows_restored&&
  b.firmware_frames==212&&b.bb_writes==174&&(b.firmware_control&0xc00003fu)==0xc000022u&&(b.bb_control&0x300007u)==0x300007u&&
  d.epoch==f.identity.epoch&&!d.active_requests&&!d.cancel_pending&&!d.control_pending&&!d.aborted&&d.discarded<=1024&&
  d.quiet_us>=250000&&d.quiet_us<=3000000&&b.quiet_age_at_accept_us<=10000;
}
inline bool encode_boot_boundary(const BootBoundaryIPC& f,std::uint8_t* out,std::size_t count){
 if(!out||count!=boot_boundary_bytes||!valid_boot_boundary(f))return false;
 if(!encode_boot_ipc(f.identity,out,boot_ipc_bytes))return false;
 boot_put_le(out+10,boot_boundary_kind,2);boot_put_le(out+12,count,4);
 const auto& b=f.facts;
 const std::uint32_t words[]={7,b.firmware_frames,b.bb_writes,b.firmware_control,b.bb_control,0,0,0,b.drain.discarded,0};
 for(unsigned i=0;i<10;++i)boot_put_le(out+136+4*i,words[i],4);
 boot_put_le(out+176,b.drain.quiet_us,8);boot_put_le(out+184,b.quiet_age_at_accept_us,8);return true;
}
inline bool decode_boot_boundary(const std::uint8_t* in,std::size_t count,BootBoundaryIPC& out){
 if(!in||count!=boot_boundary_bytes||boot_get_le(in+10,2)!=boot_boundary_kind||boot_get_le(in+12,4)!=count)return false;
 std::array<std::uint8_t,boot_ipc_bytes> common{};for(unsigned i=0;i<common.size();++i)common[i]=in[i];
 boot_put_le(common.data()+10,std::uint16_t(BootIPCKind::prepare),2);boot_put_le(common.data()+12,common.size(),4);
 BootBoundaryIPC f;if(!decode_boot_ipc(common.data(),common.size(),f.identity))return false;
 if(boot_get_le(in+136,4)!=7||boot_get_le(in+156,4)||boot_get_le(in+160,4)||boot_get_le(in+164,4)||boot_get_le(in+172,4))return false;
 auto& b=f.facts;b.cold_verified=b.windows_restored=true;b.firmware_frames=unsigned(boot_get_le(in+140,4));b.bb_writes=unsigned(boot_get_le(in+144,4));
 b.firmware_control=std::uint32_t(boot_get_le(in+148,4));b.bb_control=std::uint32_t(boot_get_le(in+152,4));
 b.drain.epoch=f.identity.epoch;b.drain.discarded=unsigned(boot_get_le(in+168,4));b.drain.quiet_us=boot_get_le(in+176,8);b.quiet_age_at_accept_us=boot_get_le(in+184,8);
 if(!valid_boot_boundary(f))return false;out=f;return true;
}
}
