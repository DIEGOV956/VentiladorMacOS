// Enumerates IOHID temperature events only. No SMC/helper write entry point.
#include "smc_bridge.h"
#include <stdio.h>

int main(void) {
    IOHIDThermalSensor_t channels[MAX_IOHID_SENSORS] = {0};
    int count = read_iohid_thermal_sensors(channels, MAX_IOHID_SENSORS);
    printf("key\tprovider_product\tinferred_category\tcelsius\n");
    for (int index = 0; index < count; ++index) {
        printf("%s\t%s\t%s\t%.3f\n", channels[index].key,
            channels[index].name, channels[index].category, channels[index].temperature);
    }
    fprintf(stderr, "%d readable IOHID temperature channels (limit %d); not a count of unique physical sensors\n",
        count, MAX_IOHID_SENSORS);
    return 0;
}
