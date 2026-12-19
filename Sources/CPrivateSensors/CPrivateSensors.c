#include "CPrivateSensors.h"

#include <notify.h>

// Bit 0 SMC + bit 1 HID temperature provider are implemented in this target.
// Bit 2 (IOReport / AppleCLPC power) is intentionally absent in v1.
uint32_t eop_private_sensor_capabilities(void) {
    return 0x1u | 0x2u;
}

int eop_thermal_pressure_read(void) {
    int token = 0;
    if (notify_register_check("com.apple.system.thermalpressurelevel", &token) != NOTIFY_STATUS_OK) {
        return -1;
    }
    uint64_t state = 0;
    int status = notify_get_state(token, &state);
    notify_cancel(token);
    if (status != NOTIFY_STATUS_OK) return -1;
    return (int)state;
}
