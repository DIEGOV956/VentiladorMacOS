#include "smc_bridge.h"
#include <objc/message.h>
#include <objc/runtime.h>
#include <string.h>
#include <math.h>
#include <dlfcn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <IOKit/IOMessage.h>

bool get_connection_audit_token(const void *connection, audit_token_t *outToken) {
    if (!connection || !outToken) return false;
    memset(outToken, 0, sizeof(audit_token_t));
    SEL selector = sel_registerName("auditToken");
    Class cls = object_getClass((id)connection);
    if (!cls || !class_respondsToSelector(cls, selector)) {
        return false;
    }
    typedef audit_token_t (*AuditTokenFunc)(id, SEL);
    AuditTokenFunc func = (AuditTokenFunc)objc_msgSend;
    *outToken = func((id)connection, selector);
    return true;
}

// Function pointers resolved dynamically via dlsym from IOKit
typedef void* (*IOHIDEventSystemClientCreate_t)(CFAllocatorRef);
typedef void (*IOHIDEventSystemClientSetMatching_t)(void*, CFDictionaryRef);
typedef CFArrayRef (*IOHIDEventSystemClientCopyServices_t)(void*);
typedef CFTypeRef (*IOHIDServiceClientCopyProperty_t)(void*, CFStringRef);
typedef void* (*IOHIDServiceClientCopyEvent_t)(void*, int64_t, int32_t, int64_t);
typedef double (*IOHIDEventGetFloatValue_t)(void*, uint32_t);

// Provider metadata is an inferred grouping, not a count of cores/diodes.
const char *iohid_thermal_category(const char *productName, const char *locationKey) {
    if (!productName || !locationKey) return "other";
        if (strstr(productName, "battery") || strstr(productName, "Battery") ||
            strncmp(locationKey, "TB", 2) == 0 || strncmp(locationKey, "Tb", 2) == 0 ||
            strncmp(locationKey, "TCh", 3) == 0) {
            return "battery";
        } else if (strstr(productName, "NAND") || strstr(productName, "SSD") || strncmp(locationKey, "TH", 2) == 0) {
            return "ssd";
        } else if (strstr(productName, "PMU") || strstr(productName, "pmu")) {
            return "other";
        } else if (strncmp(locationKey, "TG", 2) == 0 || strncmp(locationKey, "Tg", 2) == 0 ||
                   strstr(productName, "GPU") || strstr(productName, "gpu")) {
            return "gpu";
        } else if (strncmp(locationKey, "TM", 2) == 0 || strncmp(locationKey, "Tm", 2) == 0 ||
                   strstr(productName, "DRAM") || strstr(productName, "Memory") || strstr(productName, "dram")) {
            return "memory";
        } else if (strncmp(locationKey, "TN", 2) == 0 || strncmp(locationKey, "Tn", 2) == 0 ||
                   strstr(productName, "ANE") || strstr(productName, "Neural")) {
            return "other";
        } else if (strstr(productName, "eACC") || strstr(productName, "pACC") || strstr(productName, "CPU") ||
                   strstr(productName, "cpu") || strstr(productName, "E-Core") || strstr(productName, "P-Core") ||
                   strstr(productName, "pCore") || strncmp(locationKey, "Te", 2) == 0 ||
                   strncmp(locationKey, "TE", 2) == 0 || strncmp(locationKey, "Tp", 2) == 0 ||
                   strncmp(locationKey, "TC", 2) == 0 || strncmp(locationKey, "Tc", 2) == 0) {
            return "cpu";
        } else if (strstr(productName, "als") || strstr(productName, "Ambient") || strncmp(locationKey, "TA", 2) == 0) {
            return "ambient";
        } else if (strstr(productName, "tcal") || strncmp(locationKey, "TP", 2) == 0 ||
                   strncmp(locationKey, "TI", 2) == 0 || strncmp(locationKey, "TW", 2) == 0) {
            return "other";
        } else if (strncmp(locationKey, "TT", 2) == 0 || strncmp(locationKey, "TU", 2) == 0) {
            return "other";
        }

    return "other";
}

int read_iohid_thermal_sensors(IOHIDThermalSensor_t *outSensors, int maxSensors) {
    if (!outSensors || maxSensors <= 0) {
        return 0;
    }

    static IOHIDEventSystemClientCreate_t createClient = NULL;
    static IOHIDEventSystemClientSetMatching_t setMatching = NULL;
    static IOHIDEventSystemClientCopyServices_t copyServices = NULL;
    static IOHIDServiceClientCopyProperty_t copyProperty = NULL;
    static IOHIDServiceClientCopyEvent_t copyEvent = NULL;
    static IOHIDEventGetFloatValue_t getFloat = NULL;
    static bool symbolsResolved = false;

    if (!symbolsResolved) {
        createClient = (IOHIDEventSystemClientCreate_t)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
        setMatching = (IOHIDEventSystemClientSetMatching_t)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientSetMatching");
        copyServices = (IOHIDEventSystemClientCopyServices_t)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCopyServices");
        copyProperty = (IOHIDServiceClientCopyProperty_t)dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyProperty");
        copyEvent = (IOHIDServiceClientCopyEvent_t)dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyEvent");
        getFloat = (IOHIDEventGetFloatValue_t)dlsym(RTLD_DEFAULT, "IOHIDEventGetFloatValue");
        symbolsResolved = true;
    }

    if (!createClient || !setMatching || !copyServices || !copyProperty || !copyEvent || !getFloat) {
        return 0;
    }

    void *client = createClient(kCFAllocatorDefault);
    if (!client) {
        return 0;
    }

    int page = 0xff00;
    int usage = 5;
    CFNumberRef pageNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef usageNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    if (!pageNum || !usageNum) {
        if (pageNum) CFRelease(pageNum);
        if (usageNum) CFRelease(usageNum);
        CFRelease(client);
        return 0;
    }

    const void *keys[] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *values[] = { pageNum, usageNum };
    CFDictionaryRef match = CFDictionaryCreate(
        kCFAllocatorDefault,
        keys,
        values,
        2,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );

    if (!match) {
        CFRelease(pageNum);
        CFRelease(usageNum);
        CFRelease(client);
        return 0;
    }

    setMatching(client, match);
    CFArrayRef services = copyServices(client);

    CFRelease(match);
    CFRelease(pageNum);
    CFRelease(usageNum);

    if (!services) {
        CFRelease(client);
        return 0;
    }

    CFIndex serviceCount = CFArrayGetCount(services);
    int count = 0;

    for (CFIndex i = 0; i < serviceCount && count < maxSensors; i++) {
        void *s = (void *)CFArrayGetValueAtIndex(services, i);
        if (!s) continue;

        void *event = copyEvent(s, 15 /* kIOHIDEventTypeTemperature */, 0, 0);
        if (!event) continue;

        double temp = getFloat(event, 0x000F0000);
        CFRelease(event);

        // Filter out plausible temperatures (5°C to 115°C)
        if (temp < 5.0 || temp > 115.0 || !isfinite(temp)) {
            continue;
        }

        CFStringRef nameRef = (CFStringRef)copyProperty(s, CFSTR("Product"));
        CFNumberRef locRef = (CFNumberRef)copyProperty(s, CFSTR("LocationID"));

        char name[128] = "Sensor";
        char fourcc[5] = "    ";

        if (nameRef && CFGetTypeID(nameRef) == CFStringGetTypeID()) {
            CFStringGetCString(nameRef, name, sizeof(name), kCFStringEncodingUTF8);
        }
        if (nameRef) CFRelease(nameRef);

        if (locRef && CFGetTypeID(locRef) == CFNumberGetTypeID()) {
            uint32_t val = 0;
            CFNumberGetValue(locRef, kCFNumberSInt32Type, &val);
            fourcc[0] = (char)((val >> 24) & 0xff);
            fourcc[1] = (char)((val >> 16) & 0xff);
            fourcc[2] = (char)((val >> 8) & 0xff);
            fourcc[3] = (char)(val & 0xff);
            fourcc[4] = '\0';
        }
        if (locRef) CFRelease(locRef);
        for (int character = 0; character < 4; ++character) {
            if ((unsigned char)fourcc[character] < 32 || (unsigned char)fourcc[character] > 126) {
                memcpy(fourcc, "    ", 4);
                break;
            }
        }

        // The provider's Product string is evidence. Component categories
        // below are inferred groupings, never proof of a diode/core location.
        // A last-character heuristic used to label unrelated PMU channels as
        // performance/efficiency CPU cores; do not infer from suffix alone.
        const char *category = iohid_thermal_category(name, fourcc);
        const char *icon = "sensor";
        if (strcmp(category, "battery") == 0) icon = "battery.100";
        else if (strcmp(category, "ssd") == 0) icon = "internaldrive";
        else if (strcmp(category, "gpu") == 0) icon = "square.stack.3d.up.fill";
        else if (strcmp(category, "cpu") == 0) icon = "cpu";
        else if (strcmp(category, "memory") == 0) icon = "memorychip";
        else if (strcmp(category, "ambient") == 0) icon = "thermometer.medium";

        char key[64];
        if (fourcc[0] != ' ' && fourcc[0] != '\0') {
            snprintf(key, sizeof(key), "HID_%s_%ld", fourcc, (long)i);
        } else {
            snprintf(key, sizeof(key), "HID_SENS_%ld", (long)i);
        }

        strncpy(outSensors[count].name, name, sizeof(outSensors[count].name) - 1);
        outSensors[count].name[sizeof(outSensors[count].name) - 1] = '\0';

        strncpy(outSensors[count].key, key, sizeof(outSensors[count].key) - 1);
        outSensors[count].key[sizeof(outSensors[count].key) - 1] = '\0';

        strncpy(outSensors[count].category, category, sizeof(outSensors[count].category) - 1);
        outSensors[count].category[sizeof(outSensors[count].category) - 1] = '\0';

        strncpy(outSensors[count].icon, icon, sizeof(outSensors[count].icon) - 1);
        outSensors[count].icon[sizeof(outSensors[count].icon) - 1] = '\0';

        outSensors[count].temperature = temp;
        count++;
    }

    CFRelease(services);
    CFRelease(client);

    return count;
}

// ─── System Sleep / Wake Callback Implementation ────────────────────

static SystemSleepCallback_t g_systemSleepCallback = NULL;
static io_connect_t g_rootPowerPort = 0;
static IONotificationPortRef g_powerNotifyPort = NULL;
static io_object_t g_powerNotifier = 0;

static void system_power_notification_handler(void *refCon, io_service_t service, natural_t messageType, void *messageArgument) {
    (void)refCon;
    (void)service;
    switch (messageType) {
        case kIOMessageCanSystemSleep:
            IOAllowPowerChange(g_rootPowerPort, (long)messageArgument);
            break;
        case kIOMessageSystemWillSleep:
            if (g_systemSleepCallback) {
                g_systemSleepCallback(1);
            }
            IOAllowPowerChange(g_rootPowerPort, (long)messageArgument);
            break;
        case kIOMessageSystemWillNotSleep:
            // Aborted sleep transition: notify daemon to re-verify state
            if (g_systemSleepCallback) {
                g_systemSleepCallback(0);
            }
            break;
        case kIOMessageSystemWillPowerOn:
        case kIOMessageSystemHasPoweredOn:
            if (g_systemSleepCallback) {
                g_systemSleepCallback(0);
            }
            break;
        default:
            break;
    }
}

bool register_system_sleep_callback(SystemSleepCallback_t callback) {
    if (!callback) return false;
    g_systemSleepCallback = callback;
    if (g_rootPowerPort != 0) return true;

    g_rootPowerPort = IORegisterForSystemPower(NULL, &g_powerNotifyPort, system_power_notification_handler, &g_powerNotifier);
    if (g_rootPowerPort == 0) {
        return false;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(g_powerNotifyPort), kCFRunLoopDefaultMode);
    return true;
}

bool deregister_system_sleep_callback(void) {
    if (g_powerNotifyPort) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(g_powerNotifyPort), kCFRunLoopDefaultMode);
        IONotificationPortDestroy(g_powerNotifyPort);
        g_powerNotifyPort = NULL;
    }
    if (g_powerNotifier != 0) {
        IODeregisterForSystemPower(&g_powerNotifier);
        g_powerNotifier = 0;
    }
    if (g_rootPowerPort != 0) {
        IOServiceClose(g_rootPowerPort);
        g_rootPowerPort = 0;
    }
    g_systemSleepCallback = NULL;
    return true;
}
