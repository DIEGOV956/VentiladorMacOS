// smc_bridge.h
// C bridge providing SMC data structures for IOKit communication
// These structures must match the AppleSMC kernel extension layout exactly.

#ifndef smc_bridge_h
#define smc_bridge_h

#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <stddef.h>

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

// Catch ABI drift before issuing a kernel call with misplaced fields.
_Static_assert(sizeof(SMCKeyData_t) == 80, "SMC request size must be 80 bytes");
_Static_assert(offsetof(SMCKeyData_t, keyInfo) == 28, "SMC metadata offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, result) == 40, "SMC result offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, data8) == 42, "SMC command offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, data32) == 44, "SMC index offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, bytes) == 48, "SMC payload offset mismatch");

// Simplified structure for reading/writing SMC values
typedef struct {
    UInt32       key;
    UInt32       dataSize;
    UInt32       dataType;
    SMCBytes_t   bytes;
} SMCVal_t;

#include <stdbool.h>
#include <mach/message.h>

// Retrieves the audit_token_t from an NSXPCConnection instance safely.
// Returns true if the connection provides a valid audit token, false otherwise.
bool get_connection_audit_token(const void * _Nonnull connection, audit_token_t * _Nonnull outToken);

// ─── IOHID Thermal Sensors (Apple Silicon) ──────────────────────────

#define MAX_IOHID_SENSORS 128

typedef struct {
    char name[128];
    char key[64];
    char category[32];
    char icon[64];
    double temperature;
} IOHIDThermalSensor_t;

// Reads all available IOHID thermal sensors on Apple Silicon.
// Returns the number of sensors stored in outSensors (up to maxSensors).
int read_iohid_thermal_sensors(IOHIDThermalSensor_t * _Nonnull outSensors, int maxSensors);

// Pure, conservative grouping from provider metadata; not a physical location.
// Returned category is a static string and must not be freed.
const char * _Nonnull iohid_thermal_category(const char * _Nonnull productName, const char * _Nonnull locationKey);

// ─── System Sleep / Wake Callback (Kernel Power Domain) ──────────────
typedef void (*SystemSleepCallback_t)(int isSleep);

// Registers for IOKit root power domain notifications (sleep/wake).
// Invokes callback(1) on sleep and callback(0) on wake.
bool register_system_sleep_callback(SystemSleepCallback_t _Nonnull callback);

// Deregisters and releases the IOKit root power domain notification listener.
bool deregister_system_sleep_callback(void);

#endif /* smc_bridge_h */
