#ifndef C_PRIVATE_SENSORS_H
#define C_PRIVATE_SENSORS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Bitmask of private sensor backends wired up in this build.
/// Bit 0: AppleSMC provider.
/// Bit 1: IOHIDEventSystemClient temperature provider.
/// Bit 2: IOReport / AppleCLPC power provider (deferred, not in v1).
uint32_t eop_private_sensor_capabilities(void);

#pragma mark - AppleSMC

/// Opaque read-only AppleSMC connection.
typedef struct eop_smc eop_smc_t;

/// Opens the AppleSMC user client. Returns NULL when unavailable.
eop_smc_t *eop_smc_open(void);
void eop_smc_close(eop_smc_t *smc);

/// Number of SMC keys (from the `#KEY` key), or -1 on failure.
int eop_smc_key_count(eop_smc_t *smc);

/// Key at a given index as a big-endian FourCC uint32 (e.g. 'Tp01' = 0x54703031).
int eop_smc_key_at(eop_smc_t *smc, int index, uint32_t *key_out);

/// Data type (FourCC uint32) and size in bytes for a key.
int eop_smc_key_info(eop_smc_t *smc, uint32_t key, uint32_t *type_out, uint32_t *size_out);

/// Reads raw key bytes. `size` is the number of bytes to read (max 32).
/// On success writes the number of bytes returned to `read_out` (optional).
int eop_smc_read_key(eop_smc_t *smc, uint32_t key, uint32_t size, uint8_t *bytes_out,
                     uint32_t *read_out);

#pragma mark - Thermal pressure

/// Reads the 5-level system thermal pressure (`com.apple.system.thermalpressurelevel`).
/// Returns the level (>= 0) or -1 when unavailable.
int eop_thermal_pressure_read(void);

#pragma mark - IOHIDEventSystemClient temperature services

typedef struct {
    char name[64];
    double celsius;
} eop_hid_temp_t;

/// Reads all HID temperature services (PrimaryUsagePage 0xff00, PrimaryUsage 5).
/// Returns the number of entries written (<= max_count), or a negative value
/// when the private symbols cannot be resolved.
int eop_hid_read_temperatures(eop_hid_temp_t *out, int max_count);

#ifdef __cplusplus
}
#endif

#endif /* C_PRIVATE_SENSORS_H */
