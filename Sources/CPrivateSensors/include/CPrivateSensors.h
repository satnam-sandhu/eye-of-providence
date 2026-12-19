#ifndef C_PRIVATE_SENSORS_H
#define C_PRIVATE_SENSORS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Bitmask of private sensor backends wired up in this build.
/// Bit 0: AppleSMC temperature/fan provider (planned M1).
/// Bit 1: IOHIDEventSystemClient temperature provider (planned M1).
/// Bit 2: IOReport / AppleCLPC power provider (deferred, not in v1).
uint32_t eop_private_sensor_capabilities(void);

#ifdef __cplusplus
}
#endif

#endif /* C_PRIVATE_SENSORS_H */
