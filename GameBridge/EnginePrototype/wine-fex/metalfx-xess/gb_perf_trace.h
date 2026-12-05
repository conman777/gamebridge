/*
 * GameBridge lightweight live frame-phase performance tracker for KosmicKrisp.
 *
 * Gated by GAMEBRIDGE_PERF_TRACE (set to "1" for /tmp/gamebridge-perf.jsonl or
 * a custom file path). Zero overhead when unset.
 */
#ifndef GB_PERF_TRACE_H
#define GB_PERF_TRACE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

extern volatile int g_gb_perf_enabled;

void gb_perf_init_once(void);
void gb_perf_record_gpu_time(double gpu_start_s, double gpu_end_s);
void gb_perf_record_shader_compile(uint64_t duration_ns);
void gb_perf_record_metalfx(uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h);
void gb_perf_on_present(void);
void gb_perf_inc_draw(void);
void gb_perf_inc_dispatch(void);
void gb_perf_inc_render_pass(void);
void gb_perf_inc_barrier(void);
void gb_perf_inc_submit(void);

static inline void gb_perf_maybe_inc_draw(void) {
   if (__builtin_expect(g_gb_perf_enabled > 0, 0))
      gb_perf_inc_draw();
}
static inline void gb_perf_maybe_inc_dispatch(void) {
   if (__builtin_expect(g_gb_perf_enabled > 0, 0))
      gb_perf_inc_dispatch();
}
static inline void gb_perf_maybe_inc_render_pass(void) {
   if (__builtin_expect(g_gb_perf_enabled > 0, 0))
      gb_perf_inc_render_pass();
}
static inline void gb_perf_maybe_inc_barrier(void) {
   if (__builtin_expect(g_gb_perf_enabled > 0, 0))
      gb_perf_inc_barrier();
}
static inline void gb_perf_maybe_inc_submit(void) {
   if (__builtin_expect(g_gb_perf_enabled > 0, 0))
      gb_perf_inc_submit();
}

#ifdef __cplusplus
}
#endif

#endif /* GB_PERF_TRACE_H */
