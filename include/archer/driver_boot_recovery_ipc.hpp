#pragma once
#include "archer/driver_boot_recovery.hpp"
namespace archer {
inline constexpr unsigned recovery_reserve_bytes=224,recovery_receipt_bytes=248,recovery_activate_bytes=152;
inline constexpr unsigned recovery_reserve_kind=8,recovery_receipt_kind=9,recovery_activate_kind=10;
inline constexpr std::uint64_t recovery_grant_us=boot_recovery_lifetime_us;
struct BootRecoveryReserveIPC {BootIPCFrame query{};BootRecoveryPrior prior{};};
struct BootRecoveryReceiptIPC {BootRecoveryReserveIPC reservation{};std::array<std::uint8_t,16> ticket{};std::uint64_t grant_us=recovery_grant_us;};
struct BootRecoveryActivateIPC {BootIPCFrame prepare{};std::array<std::uint8_t,16> ticket{};};
inline bool valid_recovery_reserve(const BootRecoveryReserveIPC& r){
 return r.query.kind==BootIPCKind::status&&valid_boot_ipc(r.query)&&valid_recovery_prior(r.prior)&&
  r.query.request<=std::numeric_limits<std::uint64_t>::max()-3&&r.query.registry!=r.prior.registry&&r.query.instance!=r.prior.instance;
}
inline bool recovery_common(const std::uint8_t* in,std::size_t size,unsigned kind,unsigned expected,BootIPCKind common_kind,BootIPCFrame& out){
 if(!in||size<boot_ipc_bytes||size!=expected||boot_get_le(in+10,2)!=kind||boot_get_le(in+12,4)!=size)return false;
 std::array<std::uint8_t,boot_ipc_bytes> bytes{};for(unsigned i=0;i<bytes.size();++i)bytes[i]=in[i];
 boot_put_le(bytes.data()+10,std::uint16_t(common_kind),2);boot_put_le(bytes.data()+12,bytes.size(),4);
 return decode_boot_ipc(bytes.data(),bytes.size(),out);
}
inline bool encode_recovery_reserve(const BootRecoveryReserveIPC& r,std::uint8_t* out,std::size_t size){
 if(!out||size!=recovery_reserve_bytes||!valid_recovery_reserve(r)||!encode_boot_ipc(r.query,out,boot_ipc_bytes))return false;
 boot_put_le(out+10,recovery_reserve_kind,2);boot_put_le(out+12,size,4);return encode_recovery_prior(r.prior,out+136,88);
}
inline bool decode_recovery_reserve(const std::uint8_t* in,std::size_t size,BootRecoveryReserveIPC& out){
 BootRecoveryReserveIPC r;
 if(!recovery_common(in,size,recovery_reserve_kind,recovery_reserve_bytes,BootIPCKind::status,r.query)||!decode_recovery_prior(in+136,88,r.prior)||!valid_recovery_reserve(r))return false;
 out=r;return true;
}
inline bool encode_recovery_receipt(const BootRecoveryReceiptIPC& r,std::uint8_t* out,std::size_t size){
 if(!out||size!=recovery_receipt_bytes||!boot_nonzero(r.ticket.data(),16)||r.grant_us!=recovery_grant_us||!encode_recovery_reserve(r.reservation,out,recovery_reserve_bytes))return false;
 boot_put_le(out+10,recovery_receipt_kind,2);boot_put_le(out+12,size,4);
 for(unsigned i=0;i<16;++i)out[224+i]=r.ticket[i];boot_put_le(out+240,r.grant_us,8);return true;
}
inline bool decode_recovery_receipt(const std::uint8_t* in,std::size_t size,BootRecoveryReceiptIPC& out){
 if(!in||size!=recovery_receipt_bytes||boot_get_le(in+10,2)!=recovery_receipt_kind||boot_get_le(in+12,4)!=size)return false;
 std::array<std::uint8_t,recovery_reserve_bytes> common{};for(unsigned i=0;i<common.size();++i)common[i]=in[i];
 boot_put_le(common.data()+10,recovery_reserve_kind,2);boot_put_le(common.data()+12,common.size(),4);
 BootRecoveryReceiptIPC r;if(!decode_recovery_reserve(common.data(),common.size(),r.reservation))return false;
 for(unsigned i=0;i<16;++i)r.ticket[i]=in[224+i];r.grant_us=boot_get_le(in+240,8);
 if(!boot_nonzero(r.ticket.data(),16)||r.grant_us!=recovery_grant_us)return false;out=r;return true;
}
inline bool encode_recovery_activate(const BootRecoveryActivateIPC& r,std::uint8_t* out,std::size_t size){
 if(!out||size!=recovery_activate_bytes||r.prepare.kind!=BootIPCKind::prepare||!boot_nonzero(r.ticket.data(),16)||!encode_boot_ipc(r.prepare,out,boot_ipc_bytes))return false;
 boot_put_le(out+10,recovery_activate_kind,2);boot_put_le(out+12,size,4);for(unsigned i=0;i<16;++i)out[136+i]=r.ticket[i];return true;
}
inline bool decode_recovery_activate(const std::uint8_t* in,std::size_t size,BootRecoveryActivateIPC& out){
 BootRecoveryActivateIPC r;if(!recovery_common(in,size,recovery_activate_kind,recovery_activate_bytes,BootIPCKind::prepare,r.prepare))return false;
 for(unsigned i=0;i<16;++i)r.ticket[i]=in[136+i];if(!boot_nonzero(r.ticket.data(),16))return false;out=r;return true;
}
}
