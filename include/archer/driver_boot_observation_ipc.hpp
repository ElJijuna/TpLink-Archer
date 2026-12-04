#pragma once
#include "archer/driver_boot_ipc.hpp"
#include "archer/driver_boot_controls.hpp"
namespace archer {
inline constexpr unsigned boot_observation_bytes=176,boot_observation_kind=7;
struct BootObservationIPC {
 BootIPCFrame identity{};
 std::array<std::uint32_t,6> controls{};
 DriverBootControls classification=DriverBootControls::unknown;
 std::uint64_t elapsed_us=0;
};
inline bool valid_boot_observation(const BootObservationIPC& f){
 return f.identity.kind==BootIPCKind::status&&valid_boot_ipc(f.identity)&&f.elapsed_us<=1500000&&
  f.classification!=DriverBootControls::inaccessible&&f.classification==classify_driver_boot_controls(f.controls);
}
inline bool encode_boot_observation(const BootObservationIPC& f,std::uint8_t* out,std::size_t count){
 if(!out||count!=boot_observation_bytes||!valid_boot_observation(f)||!encode_boot_ipc(f.identity,out,boot_ipc_bytes))return false;
 boot_put_le(out+10,boot_observation_kind,2);boot_put_le(out+12,count,4);
 boot_put_le(out+136,std::uint32_t(f.classification),4);boot_put_le(out+140,6,4);
 for(unsigned i=0;i<6;++i)boot_put_le(out+144+4*i,f.controls[i],4);
 boot_put_le(out+168,f.elapsed_us,8);return true;
}
inline bool decode_boot_observation(const std::uint8_t* in,std::size_t count,BootObservationIPC& out){
 if(!in||count!=boot_observation_bytes||boot_get_le(in+10,2)!=boot_observation_kind||boot_get_le(in+12,4)!=count||boot_get_le(in+140,4)!=6)return false;
 std::array<std::uint8_t,boot_ipc_bytes> common{};for(unsigned i=0;i<common.size();++i)common[i]=in[i];
 boot_put_le(common.data()+10,std::uint16_t(BootIPCKind::status),2);boot_put_le(common.data()+12,common.size(),4);
 BootObservationIPC f;if(!decode_boot_ipc(common.data(),common.size(),f.identity))return false;
 f.classification=DriverBootControls(boot_get_le(in+136,4));
 for(unsigned i=0;i<6;++i)f.controls[i]=std::uint32_t(boot_get_le(in+144+4*i,4));
 f.elapsed_us=boot_get_le(in+168,8);if(!valid_boot_observation(f))return false;out=f;return true;
}
}
