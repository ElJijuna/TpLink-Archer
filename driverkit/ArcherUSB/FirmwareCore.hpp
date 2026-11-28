#pragma once
#include "archer/driver_firmware_engine.hpp"
#include "archer/driver_power_windows.hpp"
#include "archer/driver_boot_sequence.hpp"
namespace archer::driverkit {
const std::array<DriverFirmwareImage,2>& bound_firmware_images();
DriverBBTable bound_bb_table();
bool start_bound_boot(DriverBootSequence& sequence,DriverBootAdmission admission,std::uint64_t now_us);
DriverFirmwareAction next_boot_action(DriverBootSequence& sequence,std::uint64_t now_us);
bool complete_retired_boot_action(DriverBootSequence& sequence,const DriverFirmwareAction& action,std::int32_t status,std::uint32_t value,unsigned actual,std::uint64_t now_us);
bool accept_boot_drain(DriverBootSequence& sequence,DriverBootDrainProof proof,std::uint64_t now_us);
bool commit_boot(DriverBootSequence& sequence,DriverBootCommitProof proof);
// Pure action engine entry points, not USB operations or permission grants.
bool start_bound_firmware(DriverFirmwareEngine& engine,std::uint64_t epoch,std::uint64_t now_us);
DriverFirmwareAction next_firmware_action(DriverFirmwareEngine& engine,std::uint64_t now_us);
bool complete_firmware_action(DriverFirmwareEngine& engine,const DriverFirmwareAction& action,
                             std::int32_t status,std::uint32_t value,std::uint32_t actual,std::uint64_t now_us);
bool start_power_windows(DriverPowerWindows& windows,std::uint64_t epoch,std::uint64_t now_us);
DriverFirmwareAction next_power_window_action(DriverPowerWindows& windows,std::uint64_t now_us);
bool complete_power_window_action(DriverPowerWindows& windows,const DriverFirmwareAction& action,
                                 std::int32_t status,std::uint32_t value,std::uint32_t actual,std::uint64_t now_us);
bool restore_power_windows(DriverPowerWindows& windows,std::uint64_t now_us,bool body_succeeded);

bool restore_rf_windows(DriverPowerWindows& windows,std::uint64_t now_us,bool body_succeeded);
bool finish_wlan_window(DriverPowerWindows& windows,std::uint64_t now_us);
}
