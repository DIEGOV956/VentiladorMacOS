// smc_bridge.h
// C bridge providing SMC data structures for IOKit communication
// These structures must match the AppleSMC kernel extension layout exactly.

#ifndef smc_bridge_h
#define smc_bridge_h

#include <IOKit/IOKitLib.h>
#include <stdint.h>

// ─── Kernel Selectors ────────────────────────────────────────────────
#define KERNEL_INDEX_SMC      2

// ─── SMC Commands ────────────────────────────────────────────────────
#define SMC_CMD_READ_BYTES    5
#define SMC_CMD_WRITE_BYTES   6
#define SMC_CMD_READ_INDEX    8
#define SMC_CMD_READ_KEYINFO  9
#define SMC_CMD_READ_PLIMIT   11
#define SMC_CMD_READ_VERS     12

// ─── SMC Data Structures ────────────────────────────────────────────

typedef struct {
    char     major;
    char     minor;
    char     build;
    char     reserved[1];
    UInt16   release;
} SMCKeyData_vers_t;

typedef struct {
    UInt16   version;
    UInt16   length;
    UInt32   cpuPLimit;
    UInt32   gpuPLimit;
    UInt32   memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    UInt32   dataSize;
    UInt32   dataType;
    UInt8    dataAttributes;
} SMCKeyData_keyInfo_t;

typedef char SMCBytes_t[32];

// Main structure passed to/from the SMC kernel driver
typedef struct {
    UInt32                    key;
    SMCKeyData_vers_t         vers;
    SMCKeyData_pLimitData_t   pLimitData;
    SMCKeyData_keyInfo_t      keyInfo;
    UInt8                     result;
    UInt8                     status;
    UInt8                     data8;
    UInt32                    data32;
    SMCBytes_t                bytes;
} SMCKeyData_t;

// Simplified structure for reading/writing SMC values
typedef struct {
    UInt32       key;
    UInt32       dataSize;
    UInt32       dataType;
    SMCBytes_t   bytes;
} SMCVal_t;

#endif /* smc_bridge_h */
