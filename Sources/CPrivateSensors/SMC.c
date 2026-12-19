// Read-only AppleSMC user client.
//
// The SMC key layout is reverse-engineered but stable across Apple Silicon.
// We only ever read: the key count, the key list, key metadata, and key bytes.
// Nothing here writes to the SMC.

#include "CPrivateSensors.h"

#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <string.h>

#define EOP_SMC_KERNEL_INDEX 2
#define EOP_SMC_CMD_READ_BYTES 5
#define EOP_SMC_CMD_READ_INDEX 8
#define EOP_SMC_CMD_READ_KEYINFO 9

#define EOP_SMC_KEY_COUNT_KEY 0x234B4559u /* '#KEY' */
#define EOP_SMC_MAX_DATA_SIZE 32

// 80-byte SMC key data struct with explicit padding so offsets are fixed.
typedef struct {
    uint32_t key;            // 0
    uint8_t vers[6];         // 4
    uint8_t pad0[2];         // 10
    uint8_t pLimit[16];      // 12
    uint32_t dataSize;       // 28
    uint32_t dataType;       // 32
    uint8_t dataAttributes;  // 36
    uint8_t pad1[3];         // 37
    uint8_t result;          // 40
    uint8_t status;          // 41
    uint8_t data8;           // 42  (command)
    uint8_t pad2;            // 43
    uint32_t data32;         // 44  (index for READ_INDEX)
    uint8_t bytes[32];       // 48
} eop_smc_key_data_t;

_Static_assert(sizeof(eop_smc_key_data_t) == 80, "SMC key data struct must be 80 bytes");

struct eop_smc {
    io_connect_t conn;
};

static int eop_smc_call(eop_smc_t *smc, eop_smc_key_data_t *in, eop_smc_key_data_t *out) {
    size_t out_size = sizeof(*out);
    kern_return_t kr = IOConnectCallStructMethod(smc->conn, EOP_SMC_KERNEL_INDEX, in, sizeof(*in), out,
                                                 &out_size);
    if (kr != KERN_SUCCESS) return -1;
    if (out->result != 0) return -2;
    return 0;
}

eop_smc_t *eop_smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == 0) return NULL;

    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS || conn == 0) return NULL;

    eop_smc_t *smc = (eop_smc_t *)calloc(1, sizeof(eop_smc_t));
    if (!smc) {
        IOServiceClose(conn);
        return NULL;
    }
    smc->conn = conn;
    return smc;
}

void eop_smc_close(eop_smc_t *smc) {
    if (!smc) return;
    if (smc->conn != 0) IOServiceClose(smc->conn);
    free(smc);
}

int eop_smc_key_count(eop_smc_t *smc) {
    if (!smc) return -1;
    eop_smc_key_data_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = EOP_SMC_KEY_COUNT_KEY;
    in.data8 = EOP_SMC_CMD_READ_BYTES;
    in.dataSize = 4;
    if (eop_smc_call(smc, &in, &out) != 0) return -1;
    // #KEY data is a big-endian uint32.
    uint32_t count = ((uint32_t)out.bytes[0] << 24) | ((uint32_t)out.bytes[1] << 16) |
                     ((uint32_t)out.bytes[2] << 8) | (uint32_t)out.bytes[3];
    return (int)count;
}

int eop_smc_key_at(eop_smc_t *smc, int index, uint32_t *key_out) {
    if (!smc || !key_out || index < 0) return -1;
    eop_smc_key_data_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.data8 = EOP_SMC_CMD_READ_INDEX;
    in.data32 = (uint32_t)index;
    if (eop_smc_call(smc, &in, &out) != 0) return -1;
    *key_out = out.key;
    return 0;
}

int eop_smc_key_info(eop_smc_t *smc, uint32_t key, uint32_t *type_out, uint32_t *size_out) {
    if (!smc || !type_out || !size_out) return -1;
    eop_smc_key_data_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.data8 = EOP_SMC_CMD_READ_KEYINFO;
    if (eop_smc_call(smc, &in, &out) != 0) return -1;
    *type_out = out.dataType;
    *size_out = out.dataSize;
    return 0;
}

int eop_smc_read_key(eop_smc_t *smc, uint32_t key, uint32_t size, uint8_t *bytes_out,
                     uint32_t *read_out) {
    if (!smc || !bytes_out) return -1;
    if (size == 0 || size > EOP_SMC_MAX_DATA_SIZE) return -1;
    eop_smc_key_data_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.data8 = EOP_SMC_CMD_READ_BYTES;
    in.dataSize = size;
    if (eop_smc_call(smc, &in, &out) != 0) return -1;
    uint32_t returned = out.dataSize;
    if (returned == 0) returned = size;
    if (returned > EOP_SMC_MAX_DATA_SIZE) returned = EOP_SMC_MAX_DATA_SIZE;
    memcpy(bytes_out, out.bytes, returned);
    if (read_out) *read_out = returned;
    return 0;
}
