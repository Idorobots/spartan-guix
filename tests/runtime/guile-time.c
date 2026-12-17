/* Process-local clock steps: never call clock_settime or change the host clock. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>

static int (*real_clock_gettime) (clockid_t, struct timespec *);
static _Atomic int32_t offset;

__attribute__ ((constructor)) static void
initialize_clock (void)
{
  struct timespec now;
  real_clock_gettime = dlsym (RTLD_NEXT, "clock_gettime");
  if (!real_clock_gettime || real_clock_gettime (CLOCK_REALTIME, &now))
    abort ();
  /* Start Guile one day after the epoch, like an RTC-less boot. */
  offset = INT64_C (86400) - now.tv_sec;
}

void
set_test_clock_elapsed (int64_t seconds)
{
  struct timespec now;
  if (real_clock_gettime (CLOCK_REALTIME, &now))
    abort ();
  offset = INT64_C (86400) + seconds - now.tv_sec;
}

int
clock_gettime (clockid_t clock, struct timespec *result)
{
  int status = real_clock_gettime (clock, result);
  if (status == 0 && clock == CLOCK_REALTIME)
    result->tv_sec += offset;
  return status;
}
