/* Local unit check: link against the packaged libmegapixels; no camera needed.
 * See docs/pinephone.org for the invocation.  Not a CI/build prerequisite. */
#include <assert.h>
#include <dirent.h>
#include <libmegapixels.h>

static int
open_fds(void)
{
    DIR *dir = opendir("/proc/self/fd");
    assert(dir);
    int count = 0;
    while (readdir(dir))
        count++;
    closedir(dir);
    return count;
}

int
main(void)
{
    libmegapixels_camera camera = {0};
    char **paths[] = {&camera.media_path, &camera.sensor_path,
                     &camera.flash_path, &camera.video_path, &camera.lens_path};
    const int before = open_fds();

    for (unsigned int stage = 0; stage < sizeof(paths) / sizeof(paths[0]); stage++) {
        for (unsigned int i = 0; i < sizeof(paths) / sizeof(paths[0]); i++)
            *paths[i] = "/dev/null";
        *paths[stage] = "/dev/null/missing-device";
        for (int attempt = 0; attempt < 2; attempt++) {
            assert(libmegapixels_open(&camera) < 0);
            assert(camera.media_fd == 0 && camera.sensor_fd == 0);
            assert(camera.flash_fd == 0 && camera.video_fd == 0 && camera.lens_fd == 0);
            assert(open_fds() == before);
        }
    }

    /* A failed open must not prevent a later successful open and close. */
    camera.media_path = NULL; /* Skip media-controller ioctls on our fake devices. */
    camera.lens_path = camera.flash_path = NULL;
    camera.sensor_path = camera.video_path = "/dev/null";
    assert(libmegapixels_open(&camera) == 0);
    libmegapixels_close(&camera);
    assert(open_fds() == before);
    puts("Camera open failures release descriptors and allow retry.");
    return 0;
}
