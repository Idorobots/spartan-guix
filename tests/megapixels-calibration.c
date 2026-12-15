/* Exercise upstream dcp.c against installed profiles, without camera hardware. */
#define _GNU_SOURCE
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <libconfig.h>
#include "dcp.h"

bool find_calibration_by_model(size_t, char *, char *, const char *);

static void check(const char *sensor, const char *expected)
{
    char path[4096];
    assert(find_calibration_by_model(sizeof path, path, "pine64,pinephone", sensor));
    assert(strcmp(path, expected) == 0);
}

static void touch(const char *path)
{
    FILE *file = fopen(path, "w");
    assert(file);
    assert(fclose(file) == 0);
}

int main(void)
{
    const char *dirs[] = {"user", "user/megapixels", "user/megapixels/config",
                          "etc", "etc/megapixels", "etc/megapixels/config", "config"};
    for (size_t i = 0; i < sizeof dirs / sizeof *dirs; i++)
        assert(mkdir(dirs[i], 0700) == 0);
    assert(setenv("XDG_CONFIG_HOME", "user", 1) == 0);

    /* A board .conf is not a DCP profile. */
    touch("user/megapixels/config/pine64,pinephone.conf");
    check("front", DATADIR "/megapixels/config/pine64,pinephone,front.dcp");
    check("rear", DATADIR "/megapixels/config/pine64,pinephone,rear.dcp");
    const char *sensors[] = {"front", "rear"};
    for (size_t i = 0; i < 2; i++) {
        char path[4096];
        assert(find_calibration_by_model(sizeof path, path, "pine64,pinephone", sensors[i]));
        struct MPCameraCalibration calibration = parse_calibration_file(path);
        assert(calibration.color_matrix_1[0] != 0);
        free(calibration.tone_curve);
    }

    /* Use the installed device's actual camera labels, as process_pipeline.c
     * does. Lowercase fixture labels alone missed the Front/Rear mismatch. */
    config_t config;
    config_init(&config);
    assert(config_read_file(&config, CAMERA_CONFIG));
    config_setting_t *root = config_root_setting(&config);
    size_t cameras = 0;
    for (int i = 0; i < config_setting_length(root); i++) {
        config_setting_t *camera = config_setting_get_elem(root, i);
        if (config_setting_type(camera) != CONFIG_TYPE_GROUP)
            continue;
        const char *name = config_setting_name(camera);
        char path[4096];
        assert(find_calibration_by_model(sizeof path, path, "pine64,pinephone", name));
        struct MPCameraCalibration calibration = parse_calibration_file(path);
        assert(calibration.color_matrix_1[0] != 0);
        free(calibration.tone_curve);
        cameras++;
    }
    assert(cameras == 2);
    config_destroy(&config);

    touch("etc/megapixels/config/pine64,pinephone,front.dcp");
    check("front", "etc/megapixels/config/pine64,pinephone,front.dcp");
    touch("config/pine64,pinephone,front.dcp");
    check("front", "config/pine64,pinephone,front.dcp");
    touch("user/megapixels/config/pine64,pinephone,front.dcp");
    check("front", "user/megapixels/config/pine64,pinephone,front.dcp");
    char path[4096];
    assert(!find_calibration_by_model(sizeof path, path, "pine64,pinephone", "missing"));
    puts("Installed Front/Rear camera labels, DCP loading, override priority and missing-profile checks passed.");
    return 0;
}
