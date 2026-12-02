/* SPDX-License-Identifier: CC0-1.0 */
#include <e-hal.h>
#include <e-loader.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    e_platform_t platform;
    e_epiphany_t device;
    uint32_t result = 0;
    int status = EXIT_FAILURE;

    if (argc != 2) {
        fprintf(stderr, "Usage: %s DEVICE.elf | --describe\n", argv[0]);
        return EXIT_FAILURE;
    }
    if (e_init(NULL) != E_OK) {
        fprintf(stderr, "Cannot initialize the Epiphany platform description\n");
        return EXIT_FAILURE;
    }
    if (e_get_platform_info(&platform) != E_OK)
        goto finalize;
    if (strcmp(argv[1], "--describe") == 0) {
        printf("Configured Epiphany: %u x %u cores, origin (%u,%u)\n",
               platform.rows, platform.cols, platform.row, platform.col);
        status = (platform.rows == 4 && platform.cols == 4)
            ? EXIT_SUCCESS : EXIT_FAILURE;
        goto finalize;
    }

    /* This demonstration takes exclusive use of the accelerator and resets it. */
    if (e_reset_system() != E_OK) {
        fprintf(stderr, "Cannot reset Epiphany; check the driver and device permissions\n");
        goto finalize;
    }
    if (e_open(&device, 0, 0, 1, 1) != E_OK)
        goto finalize;
    if (e_reset_group(&device) != E_OK ||
        e_load(argv[1], &device, 0, 0, E_TRUE) != E_OK)
        goto close;

    for (unsigned attempt = 0; attempt < 1000; ++attempt) {
        if (e_read(&device, 0, 0, 0x6000, &result, sizeof result) != sizeof result)
            goto close;
        if (result != 0)
            break;
        usleep(1000);
    }
    if (result == ((platform.row << 6) | platform.col)) {
        printf("Epiphany core 0x%03x executed the device program\n", result);
        status = EXIT_SUCCESS;
    } else {
        fprintf(stderr, "Unexpected or timed-out Epiphany result: 0x%08x\n", result);
    }
close:
    e_close(&device);
finalize:
    e_finalize();
    return status;
}
