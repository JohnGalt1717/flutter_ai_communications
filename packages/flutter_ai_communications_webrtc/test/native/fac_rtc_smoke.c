// Native smoke test of libfac_rtc (A6a), run by tool/fac_rtc_check.sh.
//
// Plain C against the public header only: it creates and destroys a factory 100
// times. The script builds it with LeakSanitizer (-fsanitize=leak), which
// reports any allocation of the library that is still unreachable at exit, and
// runs it under strace to prove that no audio device is opened.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../../src/fac_rtc.h"

static long rss_kib(void) {
  FILE* f = fopen("/proc/self/statm", "r");
  long pages = 0, resident = 0;
  if (f == NULL) return -1;
  if (fscanf(f, "%ld %ld", &pages, &resident) != 2) resident = -1;
  fclose(f);
  return resident < 0 ? -1 : resident * 4;  // 4 KiB pages
}

int main(void) {
  if (fac_rtc_abi_version() != FAC_RTC_ABI_VERSION) {
    fprintf(stderr, "abi mismatch\n");
    return 1;
  }
  printf("libwebrtc %s\n", fac_rtc_libwebrtc_version());

  // Invalid arguments are refused without crashing.
  fac_rtc_factory* none = (fac_rtc_factory*)1;
  if (fac_rtc_factory_create(NULL, NULL) != FAC_RTC_ERR_INVALID_ARGUMENT) return 2;
  fac_rtc_factory_options bad;
  memset(&bad, 0, sizeof(bad));
  bad.struct_size = sizeof(bad);
  bad.sample_rate_hz = 44123;
  if (fac_rtc_factory_create(&bad, &none) != FAC_RTC_ERR_INVALID_ARGUMENT ||
      none != NULL) {
    return 3;
  }
  // A ring under two frames (20 ms) is refused, on either side.
  memset(&bad, 0, sizeof(bad));
  bad.struct_size = sizeof(bad);
  bad.send_ring_ms = 10;
  none = (fac_rtc_factory*)1;
  if (fac_rtc_factory_create(&bad, &none) != FAC_RTC_ERR_INVALID_ARGUMENT ||
      none != NULL) {
    return 9;
  }
  bad.send_ring_ms = 0;
  bad.recv_ring_ms = 19;
  if (fac_rtc_factory_create(&bad, &none) != FAC_RTC_ERR_INVALID_ARGUMENT) {
    return 10;
  }
  fac_rtc_factory_destroy(NULL);  // a no-op

  for (int i = 0; i < 10; i++) {  // warm-up: process-wide libwebrtc state
    fac_rtc_factory* f = NULL;
    if (fac_rtc_factory_create(NULL, &f) != FAC_RTC_OK) return 4;
    fac_rtc_factory_destroy(f);
  }
  const long before = rss_kib();
  for (int i = 0; i < 100; i++) {
    fac_rtc_factory* f = NULL;
    if (fac_rtc_factory_create(NULL, &f) != FAC_RTC_OK || f == NULL) return 5;
    fac_rtc_audio_stats stats;
    memset(&stats, 0, sizeof(stats));
    stats.struct_size = sizeof(stats);
    if (fac_rtc_factory_audio_stats(f, &stats) != FAC_RTC_OK) return 6;
    // No send stream exists, so libwebrtc never starts the record thread.
    if (stats.recording != 0 || stats.record_frames != 0) return 7;
    fac_rtc_factory_destroy(f);
  }
  const long after = rss_kib();
  printf("100 factories created and destroyed; RSS %ld -> %ld KiB\n", before,
         after);
  if (before >= 0 && after - before > 16 * 1024) {
    fprintf(stderr, "RSS grew by more than 16 MiB\n");
    return 8;
  }
  return 0;
}
