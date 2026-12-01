#pragma once
#include "archer/driver_boot_ipc.hpp"
// No Team/profile is provisioned. Keep connections denied. These constants are
// build-time policy, not properties or values supplied by a connecting process.
inline constexpr archer::BootClientPolicy archer_client_policy{"",""};

// Separate activation from metadata identity/provisioning. No current boot RPC is enabled.
inline constexpr bool archer_boot_commands_enabled=false;
