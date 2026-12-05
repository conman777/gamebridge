/*
 * GameBridge lightweight live frame-phase performance tracker for KosmicKrisp.
 */
#include "gb_perf_trace.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

volatile int g_gb_perf_enabled = -1;

static pthread_once_t g_init_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_io_lock = PTHREAD_MUTEX_INITIALIZER;
static FILE *g_trace_fp = NULL;
static int g_stderr_summary = 0;

static _Atomic uint64_t g_draws = 0;
static _Atomic uint64_t g_dispatches = 0;
static _Atomic uint64_t g_render_passes = 0;
static _Atomic uint64_t g_barriers = 0;
static _Atomic uint64_t g_submits = 0;
static _Atomic uint64_t g_gpu_ns = 0;
static _Atomic uint64_t g_shader_compiles = 0;
static _Atomic uint64_t g_shader_compile_ns = 0;
static _Atomic uint32_t g_mfx_in_w = 0;
static _Atomic uint32_t g_mfx_in_h = 0;
static _Atomic uint32_t g_mfx_out_w = 0;
static _Atomic uint32_t g_mfx_out_h = 0;

static uint64_t g_frame_index = 0;
static uint64_t g_last_present_ns = 0;
static uint64_t g_last_log_ns = 0;

static uint64_t
now_ns(void)
{
   struct timespec ts;
   clock_gettime(CLOCK_MONOTONIC, &ts);
   return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static void
gb_perf_atexit(void)
{
   pthread_mutex_lock(&g_io_lock);
   if (g_trace_fp) {
      fflush(g_trace_fp);
      fclose(g_trace_fp);
      g_trace_fp = NULL;
   }
   pthread_mutex_unlock(&g_io_lock);
}

static void
gb_perf_do_init(void)
{
   const char *env = getenv("GAMEBRIDGE_PERF_TRACE");
   if (!env || env[0] == '\0' || strcmp(env, "0") == 0) {
      g_gb_perf_enabled = 0;
      return;
   }

   const char *path = (strcmp(env, "1") == 0) ? "/tmp/gamebridge-perf.jsonl" : env;
   const char *quiet = getenv("GAMEBRIDGE_PERF_TRACE_QUIET");
   g_stderr_summary = (!quiet || strcmp(quiet, "1") != 0) ? 1 : 0;

   g_trace_fp = fopen(path, "w");
   if (!g_trace_fp) {
      fprintf(stderr, "[GameBridge Perf] Failed to open %s for writing\n", path);
      g_gb_perf_enabled = 0;
      return;
   }
   setvbuf(g_trace_fp, NULL, _IOLBF, 0);
   atexit(gb_perf_atexit);
   g_last_present_ns = now_ns();
   g_last_log_ns = g_last_present_ns;
   g_gb_perf_enabled = 1;
   fprintf(stderr, "[GameBridge Perf] Live frame tracker active -> %s\n", path);
}

void
gb_perf_init_once(void)
{
   if (__builtin_expect(g_gb_perf_enabled < 0, 0))
      pthread_once(&g_init_once, gb_perf_do_init);
}

void
gb_perf_inc_draw(void)
{
   atomic_fetch_add_explicit(&g_draws, 1, memory_order_relaxed);
}

void
gb_perf_inc_dispatch(void)
{
   atomic_fetch_add_explicit(&g_dispatches, 1, memory_order_relaxed);
}

void
gb_perf_inc_render_pass(void)
{
   atomic_fetch_add_explicit(&g_render_passes, 1, memory_order_relaxed);
}

void
gb_perf_inc_barrier(void)
{
   atomic_fetch_add_explicit(&g_barriers, 1, memory_order_relaxed);
}

void
gb_perf_inc_submit(void)
{
   atomic_fetch_add_explicit(&g_submits, 1, memory_order_relaxed);
}

void
gb_perf_record_gpu_time(double gpu_start_s, double gpu_end_s)
{
   gb_perf_init_once();
   if (__builtin_expect(g_gb_perf_enabled <= 0, 1))
      return;
   if (gpu_end_s > gpu_start_s) {
      double dt = gpu_end_s - gpu_start_s;
      if (dt < 5.0) {
         uint64_t ns = (uint64_t)(dt * 1e9);
         atomic_fetch_add_explicit(&g_gpu_ns, ns, memory_order_relaxed);
      }
   }
}

void
gb_perf_record_shader_compile(uint64_t duration_ns)
{
   gb_perf_init_once();
   if (__builtin_expect(g_gb_perf_enabled <= 0, 1))
      return;
   atomic_fetch_add_explicit(&g_shader_compiles, 1, memory_order_relaxed);
   atomic_fetch_add_explicit(&g_shader_compile_ns, duration_ns, memory_order_relaxed);
}

void
gb_perf_record_metalfx(uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h)
{
   gb_perf_init_once();
   if (__builtin_expect(g_gb_perf_enabled <= 0, 1))
      return;
   atomic_store_explicit(&g_mfx_in_w, in_w, memory_order_relaxed);
   atomic_store_explicit(&g_mfx_in_h, in_h, memory_order_relaxed);
   atomic_store_explicit(&g_mfx_out_w, out_w, memory_order_relaxed);
   atomic_store_explicit(&g_mfx_out_h, out_h, memory_order_relaxed);
}

void
gb_perf_on_present(void)
{
   gb_perf_init_once();
   if (__builtin_expect(g_gb_perf_enabled <= 0, 1))
      return;

   uint64_t now = now_ns();
   uint64_t draws = atomic_exchange_explicit(&g_draws, 0, memory_order_relaxed);
   uint64_t dispatches = atomic_exchange_explicit(&g_dispatches, 0, memory_order_relaxed);
   uint64_t passes = atomic_exchange_explicit(&g_render_passes, 0, memory_order_relaxed);
   uint64_t barriers = atomic_exchange_explicit(&g_barriers, 0, memory_order_relaxed);
   uint64_t submits = atomic_exchange_explicit(&g_submits, 0, memory_order_relaxed);
   uint64_t gpu_ns = atomic_exchange_explicit(&g_gpu_ns, 0, memory_order_relaxed);
   uint64_t sc_cnt = atomic_exchange_explicit(&g_shader_compiles, 0, memory_order_relaxed);
   uint64_t sc_ns = atomic_exchange_explicit(&g_shader_compile_ns, 0, memory_order_relaxed);
   uint32_t in_w = atomic_load_explicit(&g_mfx_in_w, memory_order_relaxed);
   uint32_t in_h = atomic_load_explicit(&g_mfx_in_h, memory_order_relaxed);
   uint32_t out_w = atomic_load_explicit(&g_mfx_out_w, memory_order_relaxed);
   uint32_t out_h = atomic_load_explicit(&g_mfx_out_h, memory_order_relaxed);

   pthread_mutex_lock(&g_io_lock);
   uint64_t frame_ns = (g_last_present_ns > 0 && now > g_last_present_ns)
                          ? (now - g_last_present_ns)
                          : 0;
   g_last_present_ns = now;
   uint64_t frame_idx = ++g_frame_index;

   double frame_ms = (double)frame_ns * 1e-6;
   double gpu_ms = (double)gpu_ns * 1e-6;
   double sc_ms = (double)sc_ns * 1e-6;
   double fps = (frame_ms > 0.01) ? (1000.0 / frame_ms) : 0.0;
   double gpu_pct = (frame_ms > 0.01) ? (100.0 * gpu_ms / frame_ms) : 0.0;
   if (gpu_pct > 100.0) gpu_pct = 100.0;

   if (g_trace_fp) {
      fprintf(g_trace_fp,
              "{\"f\":%llu,\"t_ms\":%.1f,\"frame_ms\":%.2f,\"fps\":%.1f,"
              "\"gpu_ms\":%.2f,\"gpu_pct\":%.0f,\"draws\":%llu,\"dispatches\":%llu,"
              "\"passes\":%llu,\"barriers\":%llu,\"submits\":%llu,"
              "\"shaders\":%llu,\"shader_ms\":%.2f,\"mfx_in\":[%u,%u],\"mfx_out\":[%u,%u]}\n",
              (unsigned long long)frame_idx, (double)now * 1e-6, frame_ms, fps,
              gpu_ms, gpu_pct, (unsigned long long)draws,
              (unsigned long long)dispatches, (unsigned long long)passes,
              (unsigned long long)barriers, (unsigned long long)submits,
              (unsigned long long)sc_cnt, sc_ms, in_w, in_h, out_w, out_h);
   }

   if (g_stderr_summary && (now - g_last_log_ns) >= 1000000000ULL) {
      g_last_log_ns = now;
      const char *verdict = "BALANCED";
      if (sc_ms >= 5.0)
         verdict = "SHADER-COMPILE STUTTER";
      else if (gpu_pct >= 85.0)
         verdict = "GPU-BOUND";
      else if (gpu_pct > 1.0 && gpu_pct < 65.0 && frame_ms > 17.5)
         verdict = "CPU/ENCODE-BOUND";
      fprintf(stderr,
              "[GameBridge Perf] %.1f FPS (%.1f ms) | GPU %.1f ms (%.0f%%) | "
              "draws=%llu passes=%llu barriers=%llu submits=%llu shaders=%llu (%.1f ms) -> %s\n",
              fps, frame_ms, gpu_ms, gpu_pct, (unsigned long long)draws,
              (unsigned long long)passes, (unsigned long long)barriers,
              (unsigned long long)submits, (unsigned long long)sc_cnt, sc_ms, verdict);
   }
   pthread_mutex_unlock(&g_io_lock);
}
