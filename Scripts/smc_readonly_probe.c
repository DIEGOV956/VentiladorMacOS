// Read-only SMC investigation probe. No write command is accepted.
#include "smc_bridge.h"
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

_Static_assert(sizeof(SMCKeyData_t) == 80, "Unexpected SMC ABI size");
_Static_assert(offsetof(SMCKeyData_t, keyInfo) == 28, "Unexpected key-info offset");
_Static_assert(offsetof(SMCKeyData_t, result) == 40, "Unexpected result offset");
_Static_assert(offsetof(SMCKeyData_t, data8) == 42, "Unexpected command offset");
_Static_assert(offsetof(SMCKeyData_t, data32) == 44, "Unexpected index offset");
_Static_assert(offsetof(SMCKeyData_t, bytes) == 48, "Unexpected payload offset");

static uint32_t fourcc(const char key[4]) {
    return ((uint32_t)(uint8_t)key[0] << 24) | ((uint32_t)(uint8_t)key[1] << 16)
        | ((uint32_t)(uint8_t)key[2] << 8) | (uint8_t)key[3];
}

static kern_return_t read_call(io_connect_t connection, SMCKeyData_t *input, SMCKeyData_t *output) {
    if (input->data8 != SMC_CMD_READ_KEYINFO && input->data8 != SMC_CMD_READ_BYTES
        && input->data8 != SMC_CMD_READ_INDEX) {
        return kIOReturnBadArgument;
    }
    memset(output, 0, sizeof(*output));
    size_t output_size = sizeof(*output);
    kern_return_t result = IOConnectCallStructMethod(connection, KERNEL_INDEX_SMC,
        input, sizeof(*input), output, &output_size);
    if (result != kIOReturnSuccess || output_size != sizeof(*output)) {
        memset(output, 0, sizeof(*output));
        return result == kIOReturnSuccess ? kIOReturnBadArgument : result;
    }
    return result;
}

static int catalog(io_connect_t connection) {
    SMCKeyData_t input = {0}, output = {0};
    input.key = fourcc("#KEY");
    input.data8 = SMC_CMD_READ_KEYINFO;
    if (read_call(connection, &input, &output) != kIOReturnSuccess || output.result != 0
        || output.keyInfo.dataSize != 4 || output.keyInfo.dataType != fourcc("ui32")) {
        fprintf(stderr, "No validated key count\n"); return 1;
    }
    input.keyInfo.dataSize = 4;
    input.data8 = SMC_CMD_READ_BYTES;
    if (read_call(connection, &input, &output) != kIOReturnSuccess || output.result != 0) {
        fprintf(stderr, "Cannot read key count\n"); return 1;
    }
    uint32_t count = ((uint32_t)(uint8_t)output.bytes[0] << 24)
        | ((uint32_t)(uint8_t)output.bytes[1] << 16)
        | ((uint32_t)(uint8_t)output.bytes[2] << 8) | (uint8_t)output.bytes[3];
    if (count == 0 || count > 4096) {
        fprintf(stderr, "Key count outside bounded catalog limit\n"); return 1;
    }
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    uint32_t visited = 0, thermal = 0;
    puts("key,type,size,attributes");
    for (uint32_t i = 0; i < count; ++i) {
        // A call in the kernel cannot be interrupted here; this bounds new calls.
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        if (now < start || now - start >= 2000000000ULL) {
            fprintf(stderr, "Catalog time budget reached\n"); break;
        }
        input = (SMCKeyData_t){0};
        input.data8 = SMC_CMD_READ_INDEX;
        input.data32 = i;
        if (read_call(connection, &input, &output) != kIOReturnSuccess || output.result != 0) continue;
        ++visited;
        uint32_t key = output.key;
        if ((key >> 24) != 'T') continue;
        input = (SMCKeyData_t){0};
        input.key = key;
        input.data8 = SMC_CMD_READ_KEYINFO;
        if (read_call(connection, &input, &output) != kIOReturnSuccess || output.result != 0) continue;
        // Only metadata is read for discovered thermal candidates. No arbitrary values.
        uint32_t type = output.keyInfo.dataType;
        printf("%c%c%c%c,%c%c%c%c,%u,0x%02x\n", (char)(key >> 24), (char)(key >> 16),
            (char)(key >> 8), (char)key, (char)(type >> 24), (char)(type >> 16),
            (char)(type >> 8), (char)type, output.keyInfo.dataSize, output.keyInfo.dataAttributes);
        ++thermal;
    }
    fprintf(stderr, "Listed %u thermal candidates; visited %u of %u keys\n", thermal, visited, count);
    return visited == count ? 0 : 2;
}

int main(int argc, char **argv) {
    int catalog_only = argc == 2 && strcmp(argv[1], "--catalog") == 0;
    if (argc > 1 && !catalog_only) { fprintf(stderr, "Usage: %s [--catalog]\n", argv[0]); return 1; }
    const char *keys[] = { "FNum", "F0Ac", "F0Mn", "F0Mx", "F0Tg", "F0Md", "F0md",
        "F1Ac", "F1Mn", "F1Mx", "F1Tg", "F1Md", "F1md", "FS! ", "Ftst",
        "Tp0T", "Te0T", "Tg0T", "TB0T", "Tp01", "Tp09", "Te01", "Tg0f", "Tg01", "TH0A", "#KEY", "Tp0D", "Tp0X", "Tp0Z", "Tp1b", "Tp1h", "Tp1l", "Tp1t", "Tp1p" };
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) { fprintf(stderr, "AppleSMC unavailable\n"); return 1; }
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t status = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (status != kIOReturnSuccess) { fprintf(stderr, "SMC open failed: 0x%08x\n", status); return 1; }
    if (catalog_only) {
        int result = catalog(connection);
        IOServiceClose(connection);
        return result;
    }
    puts("key,type,size,attributes,transport,firmware,raw");
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i) {
        SMCKeyData_t input = {0}, output = {0};
        input.key = fourcc(keys[i]);
        input.data8 = SMC_CMD_READ_KEYINFO;
        status = read_call(connection, &input, &output);
        if (status != kIOReturnSuccess || output.result != 0) {
            printf("%.4s,,0,0,0x%08x,0x%02x,\n", keys[i], status, output.result);
            continue;
        }
        SMCKeyData_keyInfo_t metadata = output.keyInfo;
        char type[5] = { (char)(metadata.dataType >> 24), (char)(metadata.dataType >> 16),
            (char)(metadata.dataType >> 8), (char)metadata.dataType, 0 };
        if (metadata.dataSize == 0 || metadata.dataSize > 32) {
            printf("%.4s,%.4s,%u,0x%02x,invalid-size,,\n", keys[i], type, metadata.dataSize, metadata.dataAttributes);
            continue;
        }
        input.keyInfo.dataSize = metadata.dataSize;
        input.data8 = SMC_CMD_READ_BYTES;
        status = read_call(connection, &input, &output);
        printf("%.4s,%.4s,%u,0x%02x,0x%08x,0x%02x,", keys[i], type,
            metadata.dataSize, metadata.dataAttributes, status, output.result);
        if (status == kIOReturnSuccess && output.result == 0) {
            for (size_t j = 0; j < metadata.dataSize; ++j) { printf("%02x", (uint8_t)output.bytes[j]); }
        }
        putchar('\n');
    }
    IOServiceClose(connection);
    return 0;
}
