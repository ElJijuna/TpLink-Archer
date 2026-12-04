#include "archer/driver_boot_observation_ipc.hpp"
#include <fstream>
#include <cassert>
#include <iostream>
int main(){
 using namespace archer;
 std::array<std::uint8_t,boot_observation_bytes> raw{};
 std::ifstream input("tests/fixtures/boot-observation-stage207.bin",std::ios::binary);input.read(reinterpret_cast<char*>(raw.data()),raw.size());assert(input.gcount()==raw.size());
 BootObservationIPC report;assert(decode_boot_observation(raw.data(),raw.size(),report));
 assert(report.classification==DriverBootControls::cold_controls_only&&report.elapsed_us==1200&&report.identity.request==1);
 std::array<std::uint8_t,boot_observation_bytes> encoded{};assert(encode_boot_observation(report,encoded.data(),encoded.size()));assert(encoded==raw);
 for(unsigned n=0;n<raw.size();++n)assert(!decode_boot_observation(raw.data(),n,report));
 BootIPCFrame command;assert(!decode_boot_ipc(raw.data(),raw.size(),command));
 for(unsigned at:{0u,8u,10u,12u,72u,88u,96u,104u,136u,140u,144u,149u}){auto bad=raw;bad[at]^=0xff;assert(!decode_boot_observation(bad.data(),bad.size(),report));}
 assert(decode_boot_observation(raw.data(),raw.size(),report));
 report.classification=DriverBootControls::running_controls_only;assert(!valid_boot_observation(report));
 report.classification=DriverBootControls::cold_controls_only;report.elapsed_us=1500001;assert(!valid_boot_observation(report));
 for(unsigned i=0;i<6;++i){auto bad=raw;boot_put_le(bad.data()+144+4*i,0xdeadbeef,4);assert(!decode_boot_observation(bad.data(),bad.size(),report));}
 std::cout<<"Boot observation C++: independent fixture roundtrip, 176 truncations, metadata isolation, classifier and duration rejection passed\n";
}
