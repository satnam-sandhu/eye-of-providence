#include "CPrivateSensors.h"

// All private framework access (AppleSMC via IOKit, IOHIDEventSystemClient,
// and later IOReport) lives behind this C target and is resolved at runtime
// with dlopen/dlsym so a missing symbol can never prevent the app from
// launching. The providers are implemented in M1.

uint32_t eop_private_sensor_capabilities(void) {
    // M0 scaffold: no private backends compiled in yet.
    return 0;
}
