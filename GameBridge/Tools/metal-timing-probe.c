// Calibrate the exact native-bridge timing header, including process isolation.
#include "gamebridge_metal_timing.h"
#include <math.h>
#include <sys/resource.h>

int main(int argc, char **argv) {
  static atomic_uint rows;
  if (argc == 2 && !strcmp(argv[1], "--unrelated")) setprogname("unrelated.exe");
  else if (argc == 2 && !strcmp(argv[1], "--cap")) {
    for (int i = 0; i < 130; ++i) {
      struct gb_metal_stamp t = gb_metal_begin(&rows);
      usleep(60000);
      gb_metal_end("cap_test", t);
    }
    return 0;
  } else if (argc != 1) return 2;
  struct gb_metal_stamp t = gb_metal_begin(&rows);
  usleep(80000);
  gb_metal_end("known_sleep", t);
  struct rusage before, after;
  if (getrusage(RUSAGE_SELF, &before)) return 3;
  t = gb_metal_begin(&rows);
  const uint64_t until = gb_metal_thread_cpu() + 60000000;
  const uint64_t deadline = gb_metal_clock(CLOCK_MONOTONIC) + 5000000000ull;
  volatile double value = 1.25;
  while (gb_metal_thread_cpu() < until) {
    if (gb_metal_clock(CLOCK_MONOTONIC) >= deadline) return 4;
    for (int i = 0; i < 1000; ++i) value = sqrt(value + 1.25);
  }
  gb_metal_end("known_cpu", t);
  if (getrusage(RUSAGE_SELF, &after)) return 3;
  const long long process_cpu_us =
      (after.ru_utime.tv_sec - before.ru_utime.tv_sec + after.ru_stime.tv_sec - before.ru_stime.tv_sec) * 1000000ll +
      after.ru_utime.tv_usec - before.ru_utime.tv_usec + after.ru_stime.tv_usec - before.ru_stime.tv_usec;
  fprintf(stdout, "process_cpu_us=%lld\n", process_cpu_us);
  return 0;
}
