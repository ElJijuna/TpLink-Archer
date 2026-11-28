#include "FirmwareCore.hpp"
#include "BoundFirmware.hpp"
namespace archer::driverkit {
DriverBBTable bound_bb_table(){return driver_bound_bb;}
bool start_bound_boot(DriverBootSequence& sequence,DriverBootAdmission admission,std::uint64_t now_us){return sequence.begin(driver_bound_firmware,driver_bound_bb,admission,now_us);}
DriverFirmwareAction next_boot_action(DriverBootSequence& sequence,std::uint64_t now_us){return sequence.next(now_us);}
bool complete_retired_boot_action(DriverBootSequence& sequence,const DriverFirmwareAction& action,std::int32_t status,std::uint32_t value,unsigned actual,std::uint64_t now_us){return sequence.complete_retired_action(action,status,value,actual,now_us);}
bool accept_boot_drain(DriverBootSequence& sequence,DriverBootDrainProof proof,std::uint64_t now_us){return sequence.accept_drain(proof,now_us);}
bool commit_boot(DriverBootSequence& sequence,DriverBootCommitProof proof){return sequence.commit(proof);}

const std::array<DriverFirmwareImage,2>& bound_firmware_images(){return driver_bound_firmware;}
bool start_bound_firmware(DriverFirmwareEngine& engine,std::uint64_t epoch,std::uint64_t now_us){
 return engine.begin(driver_bound_firmware,epoch,now_us);
}
DriverFirmwareAction next_firmware_action(DriverFirmwareEngine& engine,std::uint64_t now_us){return engine.next(now_us);}
bool complete_firmware_action(DriverFirmwareEngine& engine,const DriverFirmwareAction& action,
                             std::int32_t status,std::uint32_t value,std::uint32_t actual,std::uint64_t now_us){
 return engine.complete(action,status,value,actual,now_us);
}

bool start_power_windows(DriverPowerWindows& windows,std::uint64_t epoch,std::uint64_t now_us){return windows.begin(epoch,now_us,true);}
DriverFirmwareAction next_power_window_action(DriverPowerWindows& windows,std::uint64_t now_us){return windows.next(now_us);}
bool complete_power_window_action(DriverPowerWindows& windows,const DriverFirmwareAction& action,
                                 std::int32_t status,std::uint32_t value,std::uint32_t actual,std::uint64_t now_us){
 return windows.complete(action,status,value,actual,now_us);
}
bool restore_power_windows(DriverPowerWindows& windows,std::uint64_t now_us,bool body_succeeded){return windows.close(now_us,body_succeeded);}

bool restore_rf_windows(DriverPowerWindows& windows,std::uint64_t now_us,bool body_succeeded){return windows.close_rf(now_us,body_succeeded);}
bool finish_wlan_window(DriverPowerWindows& windows,std::uint64_t now_us){return windows.finish_wlan(now_us);}
}
