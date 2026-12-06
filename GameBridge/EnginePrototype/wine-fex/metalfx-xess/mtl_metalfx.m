/*
 * GameBridge MetalFX 4 Temporal Scaler + Frame Interpolator bridge for KosmicKrisp (Metal 4).
 */
#import <Foundation/Foundation.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>

#include "mtl_bridge.h"
#include "gb_perf_trace.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct gb_mfx_slot {
   uint32_t max_in_w;
   uint32_t max_in_h;
   uint32_t out_w;
   uint32_t out_h;
   MTLPixelFormat color_fmt;
   MTLPixelFormat depth_fmt;
   MTLPixelFormat motion_fmt;
   MTLPixelFormat output_fmt;
   MTLPixelFormat reactive_fmt;
   bool auto_exposure;
   bool high_res_mv;
   bool jittered_mv;
   void *dev_ptr;
   id<MTL4FXTemporalScaler> scaler;
};

#define GB_MFX_SLOTS 8
static struct gb_mfx_slot g_mfx_slots[GB_MFX_SLOTS];
static uint32_t g_mfx_next_slot = 0;
static pthread_mutex_t g_mfx_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_mfx_log_frames = 0;
static int g_mfx_env_checked = 0;
static float g_mfx_jitter_sign_x = 1.0f;
static float g_mfx_jitter_sign_y = 1.0f;
static float g_mfx_mv_sign_x = 1.0f;
static float g_mfx_mv_sign_y = 1.0f;
static int g_mfx_force_auto_exp = 0;
static int g_mfx_bad_exp_warned = 0;

static float
mfx_parse_env_float(const char *name, float def_val)
{
   const char *v = getenv(name);
   if (!v || v[0] == '\0')
      return def_val;
   char *end = NULL;
   float parsed = strtof(v, &end);
   if (end == v)
      return def_val;
   return parsed;
}

static void
mfx_load_env_locked(void)
{
   if (g_mfx_env_checked)
      return;
   g_mfx_jitter_sign_x = mfx_parse_env_float("GAMEBRIDGE_MFX_JITTER_SIGN_X", 1.0f);
   g_mfx_jitter_sign_y = mfx_parse_env_float("GAMEBRIDGE_MFX_JITTER_SIGN_Y", 1.0f);
   g_mfx_mv_sign_x = mfx_parse_env_float("GAMEBRIDGE_MFX_MV_SIGN_X", 1.0f);
   g_mfx_mv_sign_y = mfx_parse_env_float("GAMEBRIDGE_MFX_MV_SIGN_Y", 1.0f);
   const char *fa = getenv("GAMEBRIDGE_MFX_FORCE_AUTO_EXPOSURE");
   g_mfx_force_auto_exp = (fa && strcmp(fa, "1") == 0) ? 1 : 0;
   g_mfx_env_checked = 1;
}

/* Latest temporal frame inputs snapshotted for MTL4FXFrameInterpolator */
struct gb_fg_state {
   int env_checked;
   int enabled;
   int logged_once;
   void *dev_ptr;
   id<MTLTexture> last_depth;
   id<MTLTexture> last_motion;
   uint32_t in_w;
   uint32_t in_h;
   float jitter_x;
   float jitter_y;
   float mv_scale_x;
   float mv_scale_y;
   bool depth_reversed;
   bool pending_reset;

   /* Frame interpolator instance & history */
   id<MTL4FXFrameInterpolator> fi;
   id<MTLTexture> prev_color;
   uint32_t fi_in_w;
   uint32_t fi_in_h;
   uint32_t fi_out_w;
   uint32_t fi_out_h;
   MTLPixelFormat fi_color_fmt;
   MTLPixelFormat fi_depth_fmt;
   MTLPixelFormat fi_motion_fmt;
   bool manages_prev_color;
   bool prev_valid;
   double last_present_time;

   /* Metal 4 command ring for framegen */
   id<MTL4CommandAllocator> allocs[4];
   id<MTLResidencySet> res_set;
   id<MTL4CommandQueue> res_queue;
   id<MTLSharedEvent> event;
   uint64_t seq;
};

static struct gb_fg_state g_fg;

static double
now_seconds(void)
{
   struct timespec ts;
   clock_gettime(CLOCK_MONOTONIC, &ts);
   return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static int
fg_is_enabled(void)
{
   if (!g_fg.env_checked) {
      const char *v = getenv("GAMEBRIDGE_METALFX_FRAME_GEN");
      g_fg.enabled = (v && strcmp(v, "1") == 0) ? 1 : 0;
      g_fg.env_checked = 1;
   }
   return g_fg.enabled;
}

bool
mtl_encode_metalfx_temporal(mtl_device *dev_handle,
                            mtl_compiler *compiler_handle,
                            mtl_command_buffer *cmd_buf_handle,
                            mtl_texture *color_handle,
                            mtl_texture *depth_handle,
                            mtl_texture *motion_handle,
                            mtl_texture *output_handle,
                            mtl_texture *exposure_handle,
                            mtl_texture *reactive_handle,
                            uint32_t in_w, uint32_t in_h,
                            uint32_t out_w, uint32_t out_h,
                            float jitter_x, float jitter_y,
                            float mv_scale_x, float mv_scale_y,
                            float pre_exposure, uint32_t init_flags,
                            bool reset, bool depth_reversed)
{
   if (!dev_handle || !compiler_handle || !cmd_buf_handle ||
       !color_handle || !depth_handle || !motion_handle || !output_handle)
      return false;

   @autoreleasepool {
      id<MTLDevice> dev = (__bridge id<MTLDevice>)dev_handle;
      id<MTL4Compiler> compiler = (__bridge id<MTL4Compiler>)compiler_handle;
      id<MTL4CommandBuffer> cmd_buf = (__bridge id<MTL4CommandBuffer>)cmd_buf_handle;
      id<MTLTexture> color = (__bridge id<MTLTexture>)color_handle;
      id<MTLTexture> depth = (__bridge id<MTLTexture>)depth_handle;
      id<MTLTexture> motion = (__bridge id<MTLTexture>)motion_handle;
      id<MTLTexture> output = (__bridge id<MTLTexture>)output_handle;
      id<MTLTexture> exposure = exposure_handle ? (__bridge id<MTLTexture>)exposure_handle : nil;
      id<MTLTexture> reactive = reactive_handle ? (__bridge id<MTLTexture>)reactive_handle : nil;

      uint32_t max_in_w = (uint32_t)color.width;
      uint32_t max_in_h = (uint32_t)color.height;
      if (in_w == 0 || in_w > max_in_w) in_w = max_in_w;
      if (in_h == 0 || in_h > max_in_h) in_h = max_in_h;
      if (out_w == 0) out_w = (uint32_t)output.width;
      if (out_h == 0) out_h = (uint32_t)output.height;

      MTLPixelFormat color_fmt = color.pixelFormat;
      MTLPixelFormat depth_fmt = depth.pixelFormat;
      MTLPixelFormat motion_fmt = motion.pixelFormat;
      MTLPixelFormat output_fmt = output.pixelFormat;
      MTLPixelFormat reactive_fmt = reactive ? reactive.pixelFormat : MTLPixelFormatInvalid;
      MTLPixelFormat raw_exposure_fmt = exposure ? exposure.pixelFormat : MTLPixelFormatInvalid;
      bool high_res_mv = (init_flags & (1u << 0)) != 0;
      bool jittered_mv = (init_flags & (1u << 7)) != 0;

      pthread_mutex_lock(&g_mfx_lock);
      mfx_load_env_locked();

      if (g_mfx_force_auto_exp) {
         exposure = nil;
      } else if (exposure != nil && exposure.pixelFormat != MTLPixelFormatR16Float) {
         if (!g_mfx_bad_exp_warned) {
            g_mfx_bad_exp_warned = 1;
            fprintf(stderr,
                    "[GameBridge MetalFX4] WARNING: exposureTexture pixelFormat=%lu != MTLPixelFormatR16Float (%lu); falling back to autoExposureEnabled=YES\n",
                    (unsigned long)exposure.pixelFormat,
                    (unsigned long)MTLPixelFormatR16Float);
         }
         exposure = nil;
      }
      bool auto_exposure = (exposure == nil);
      float adj_jx = jitter_x * g_mfx_jitter_sign_x;
      float adj_jy = jitter_y * g_mfx_jitter_sign_y;
      float adj_mvx = mv_scale_x * g_mfx_mv_sign_x;
      float adj_mvy = mv_scale_y * g_mfx_mv_sign_y;
      bool created_scaler = false;

      id<MTL4FXTemporalScaler> scaler = nil;
      for (uint32_t i = 0; i < GB_MFX_SLOTS; i++) {
         struct gb_mfx_slot *s = &g_mfx_slots[i];
         if (s->scaler &&
             s->dev_ptr == dev_handle &&
             s->max_in_w == max_in_w && s->max_in_h == max_in_h &&
             s->out_w == out_w && s->out_h == out_h &&
             s->color_fmt == color_fmt && s->depth_fmt == depth_fmt &&
             s->motion_fmt == motion_fmt && s->output_fmt == output_fmt &&
             s->reactive_fmt == reactive_fmt &&
             s->auto_exposure == auto_exposure &&
             s->high_res_mv == high_res_mv &&
             s->jittered_mv == jittered_mv) {
            scaler = s->scaler;
            break;
         }
      }

      if (!scaler) {
         MTLFXTemporalScalerDescriptor *desc = [MTLFXTemporalScalerDescriptor new];
         desc.inputWidth = max_in_w;
         desc.inputHeight = max_in_h;
         desc.outputWidth = out_w;
         desc.outputHeight = out_h;
         desc.colorTextureFormat = color_fmt;
         desc.depthTextureFormat = depth_fmt;
         desc.motionTextureFormat = motion_fmt;
         desc.outputTextureFormat = output_fmt;
         desc.autoExposureEnabled = auto_exposure ? YES : NO;
         if (reactive != nil) {
            desc.reactiveMaskTextureEnabled = YES;
            desc.reactiveMaskTextureFormat = reactive_fmt;
         }
#if defined(MAC_OS_VERSION_27_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= MAC_OS_VERSION_27_0
         if (@available(macOS 27.0, *)) {
            desc.outputResolutionMotionVectorsEnabled = high_res_mv ? YES : NO;
            desc.jitteredMotionVectorsEnabled = jittered_mv ? YES : NO;
         }
#endif
         desc.inputContentPropertiesEnabled = YES;
         desc.inputContentMinScale = 1.0f;
         desc.inputContentMaxScale = 3.0f;

         scaler = [desc newTemporalScalerWithDevice:dev compiler:compiler];
         if (!scaler) {
            desc.inputContentPropertiesEnabled = NO;
            desc.inputWidth = in_w;
            desc.inputHeight = in_h;
            scaler = [desc newTemporalScalerWithDevice:dev compiler:compiler];
         }
         if (!scaler) {
            fprintf(stderr,
                    "[GameBridge MetalFX4] Failed to create MTL4FXTemporalScaler (%ux%u -> %ux%u fmt=%lu/%lu/%lu/%lu)\n",
                    in_w, in_h, out_w, out_h,
                    (unsigned long)color_fmt, (unsigned long)depth_fmt,
                    (unsigned long)motion_fmt, (unsigned long)output_fmt);
            pthread_mutex_unlock(&g_mfx_lock);
            return false;
         }
         uint32_t idx = g_mfx_next_slot++ % GB_MFX_SLOTS;
         struct gb_mfx_slot *s = &g_mfx_slots[idx];
         s->max_in_w = max_in_w;
         s->max_in_h = max_in_h;
         s->out_w = out_w;
         s->out_h = out_h;
         s->color_fmt = color_fmt;
         s->depth_fmt = depth_fmt;
         s->motion_fmt = motion_fmt;
         s->output_fmt = output_fmt;
         s->reactive_fmt = reactive_fmt;
         s->auto_exposure = auto_exposure;
         s->high_res_mv = high_res_mv;
         s->jittered_mv = jittered_mv;
         s->dev_ptr = dev_handle;
         s->scaler = scaler;
         reset = true;
         created_scaler = true;
      }

      scaler.colorTexture = color;
      scaler.depthTexture = depth;
      scaler.motionTexture = motion;
      scaler.outputTexture = output;
      if (exposure != nil) {
         scaler.exposureTexture = exposure;
      }
      if (reactive != nil) {
         scaler.reactiveMaskTexture = reactive;
      }
      scaler.preExposure = (pre_exposure > 0.0f) ? pre_exposure : 1.0f;
      scaler.inputContentWidth = in_w;
      scaler.inputContentHeight = in_h;
      scaler.jitterOffsetX = adj_jx;
      scaler.jitterOffsetY = adj_jy;
      scaler.motionVectorScaleX = adj_mvx;
      scaler.motionVectorScaleY = adj_mvy;
      scaler.reset = reset ? YES : NO;
      scaler.depthReversed = depth_reversed ? YES : NO;

      [scaler encodeToCommandBuffer:cmd_buf];
      gb_perf_record_metalfx(in_w, in_h, out_w, out_h);

      /* Snapshot depth + motion for MTL4FXFrameInterpolator if frame gen is enabled */
      if (fg_is_enabled()) {
         g_fg.dev_ptr = dev_handle;
         g_fg.last_depth = depth;
         g_fg.last_motion = motion;
         g_fg.in_w = in_w;
         g_fg.in_h = in_h;
         g_fg.jitter_x = adj_jx;
         g_fg.jitter_y = adj_jy;
         g_fg.mv_scale_x = adj_mvx;
         g_fg.mv_scale_y = adj_mvy;
         g_fg.depth_reversed = depth_reversed;
         if (reset) g_fg.pending_reset = true;
      }

      if (created_scaler || g_mfx_log_frames < 3) {
         if (g_mfx_log_frames < 3)
            g_mfx_log_frames++;
         fprintf(stderr,
                 "[GameBridge MetalFX4] %s (f%d): MTL4FXTemporalScaler %ux%u -> %ux%u "
                 "(fmt=%lu/%lu/%lu/%lu expFmt=%lu autoExp=%d expTex=%d reactive=%d hiResMV=%d jitMV=%d "
                 "jx=%.4f jy=%.4f mvx=%.4f mvy=%.4f rev=%d preExp=%.3f flags=0x%x)\n",
                 created_scaler ? "Created" : "Frame",
                 g_mfx_log_frames,
                 in_w, in_h, out_w, out_h,
                 (unsigned long)color_fmt, (unsigned long)depth_fmt,
                 (unsigned long)motion_fmt, (unsigned long)output_fmt,
                 (unsigned long)raw_exposure_fmt,
                 auto_exposure ? 1 : 0, exposure != nil ? 1 : 0,
                 reactive != nil ? 1 : 0, high_res_mv ? 1 : 0,
                 jittered_mv ? 1 : 0,
                 adj_jx, adj_jy, adj_mvx, adj_mvy,
                 depth_reversed ? 1 : 0,
                 (pre_exposure > 0.0f) ? pre_exposure : 1.0f,
                 init_flags);
      }
      pthread_mutex_unlock(&g_mfx_lock);
      return true;
   }
}

void
mtl_metalfx_framegen_before_present(mtl_device *dev_handle,
                                    mtl_compiler *compiler_handle,
                                    mtl_command_queue *queue_handle,
                                    void *drawable_ptr)
{
   if (!fg_is_enabled())
      return;
   if (!dev_handle || !compiler_handle || !queue_handle || !drawable_ptr)
      return;

   @autoreleasepool {
      pthread_mutex_lock(&g_mfx_lock);
      if (g_fg.dev_ptr != dev_handle || !g_fg.last_depth || !g_fg.last_motion) {
         pthread_mutex_unlock(&g_mfx_lock);
         return;
      }

      id<MTLDevice> dev = (__bridge id<MTLDevice>)dev_handle;
      id<MTL4Compiler> compiler = (__bridge id<MTL4Compiler>)compiler_handle;
      id<MTL4CommandQueue> queue = (__bridge id<MTL4CommandQueue>)queue_handle;
      id<CAMetalDrawable> real_drawable = (__bridge id<CAMetalDrawable>)drawable_ptr;
      id<MTLTexture> real_tex = real_drawable.texture;
      CAMetalLayer *layer = real_drawable.layer;
      if (!real_tex || !layer) {
         pthread_mutex_unlock(&g_mfx_lock);
         return;
      }

      uint32_t out_w = (uint32_t)real_tex.width;
      uint32_t out_h = (uint32_t)real_tex.height;
      uint32_t in_w = (uint32_t)g_fg.last_depth.width;
      uint32_t in_h = (uint32_t)g_fg.last_depth.height;
      MTLPixelFormat color_fmt = real_tex.pixelFormat;
      MTLPixelFormat depth_fmt = g_fg.last_depth.pixelFormat;
      MTLPixelFormat motion_fmt = g_fg.last_motion.pixelFormat;

      /* Lazily initialize 4-slot Metal 4 command allocator ring */
      if (!g_fg.event) {
         g_fg.event = [dev newSharedEvent];
         for (int i = 0; i < 4; i++)
            g_fg.allocs[i] = [dev newCommandAllocator];
      }

      /* Recreate interpolator + prev_color if dimensions or formats changed */
      if (!g_fg.fi || (!g_fg.manages_prev_color && !g_fg.prev_color) ||
          g_fg.fi_out_w != out_w || g_fg.fi_out_h != out_h ||
          g_fg.fi_in_w != in_w || g_fg.fi_in_h != in_h ||
          g_fg.fi_color_fmt != color_fmt ||
          g_fg.fi_depth_fmt != depth_fmt ||
          g_fg.fi_motion_fmt != motion_fmt) {
         MTLFXFrameInterpolatorDescriptor *desc = [MTLFXFrameInterpolatorDescriptor new];
         desc.inputWidth = in_w;
         desc.inputHeight = in_h;
         desc.outputWidth = out_w;
         desc.outputHeight = out_h;
         desc.colorTextureFormat = color_fmt;
         desc.outputTextureFormat = color_fmt;
         desc.depthTextureFormat = depth_fmt;
         desc.motionTextureFormat = motion_fmt;
         desc.uiTextureFormat = MTLPixelFormatInvalid;

         bool internal_prev = false;
#if defined(MAC_OS_VERSION_27_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= MAC_OS_VERSION_27_0
         if (@available(macOS 27.0, *)) {
            desc.requiresPrevColorTexture = NO;
            internal_prev = true;
         }
#endif

         id<MTL4FXFrameInterpolator> fi = [desc newFrameInterpolatorWithDevice:dev compiler:compiler];
         if (!fi && internal_prev) {
#if defined(MAC_OS_VERSION_27_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= MAC_OS_VERSION_27_0
            if (@available(macOS 27.0, *)) {
               desc.requiresPrevColorTexture = YES;
            }
#endif
            internal_prev = false;
            fi = [desc newFrameInterpolatorWithDevice:dev compiler:compiler];
         }
         if (!fi) {
            fprintf(stderr,
                    "[GameBridge MetalFX4 FG] Failed to create MTL4FXFrameInterpolator (%ux%u depth/mv=%ux%u fmt=%lu/%lu/%lu)\n",
                    out_w, out_h, in_w, in_h,
                    (unsigned long)color_fmt, (unsigned long)depth_fmt, (unsigned long)motion_fmt);
            g_fg.enabled = 0;
            pthread_mutex_unlock(&g_mfx_lock);
            return;
         }

         id<MTLTexture> prev = nil;
         if (!internal_prev) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:color_fmt
                                                                                          width:out_w
                                                                                         height:out_h
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = fi.colorTextureUsage | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            prev = [dev newTextureWithDescriptor:td];
            if (!prev) {
               pthread_mutex_unlock(&g_mfx_lock);
               return;
            }
         }

         g_fg.fi = fi;
         g_fg.prev_color = prev;
         g_fg.manages_prev_color = internal_prev;
         g_fg.fi_in_w = in_w;
         g_fg.fi_in_h = in_h;
         g_fg.fi_out_w = out_w;
         g_fg.fi_out_h = out_h;
         g_fg.fi_color_fmt = color_fmt;
         g_fg.fi_depth_fmt = depth_fmt;
         g_fg.fi_motion_fmt = motion_fmt;
         g_fg.prev_valid = false;
         g_fg.pending_reset = true;

         /* Make prev_color resident for Metal 4 command buffers when client-managed */
         if (g_fg.res_set && g_fg.res_queue) {
            [g_fg.res_queue removeResidencySet:g_fg.res_set];
         }
         g_fg.res_set = nil;
         g_fg.res_queue = nil;
         if (prev) {
            MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
            rsd.initialCapacity = 8;
            NSError *rsd_err = nil;
            g_fg.res_set = [dev newResidencySetWithDescriptor:rsd error:&rsd_err];
            if (!g_fg.res_set && rsd_err) {
               fprintf(stderr, "[GameBridge MetalFX4] newResidencySetWithDescriptor failed: %s\n",
                       rsd_err.localizedDescription.UTF8String);
            }
            if (g_fg.res_set) {
               [g_fg.res_set addAllocation:prev];
               [g_fg.res_set commit];
               [queue addResidencySet:g_fg.res_set];
               g_fg.res_queue = queue;
            }
         }
      }

      if (g_fg.res_set && g_fg.res_queue != queue) {
         if (g_fg.res_queue)
            [g_fg.res_queue removeResidencySet:g_fg.res_set];
         [queue addResidencySet:g_fg.res_set];
         g_fg.res_queue = queue;
      }

      /* Wait for allocator slot if still in flight (3 frames behind) */
      uint64_t next_seq = g_fg.seq + 1;
      if (next_seq > 3) {
         uint64_t wait_val = next_seq - 3;
         if (g_fg.event.signaledValue < wait_val)
            [g_fg.event waitUntilSignaledValue:wait_val timeoutMS:50];
      }
      id<MTL4CommandAllocator> alloc = g_fg.allocs[next_seq & 3];
      [alloc reset];
      id<MTL4CommandBuffer> cb = [dev newCommandBuffer];
      if (!cb) {
         pthread_mutex_unlock(&g_mfx_lock);
         return;
      }

      double t_now = now_seconds();
      float dt = (g_fg.last_present_time > 0.0) ? (float)(t_now - g_fg.last_present_time) : (1.0f / 60.0f);
      if (dt < 0.002f) dt = 0.002f;
      if (dt > 0.1f) dt = 0.1f;
      g_fg.last_present_time = t_now;

      id<CAMetalDrawable> interp_drawable = nil;
      if (g_fg.prev_valid || g_fg.manages_prev_color) {
         interp_drawable = [layer nextDrawable];
      }

      [cb beginCommandBufferWithAllocator:alloc];
      if (g_fg.res_set)
         [cb useResidencySet:g_fg.res_set];
      if (interp_drawable && interp_drawable.texture) {
         /* Ensure the preceding real-frame render/blit writes to real_tex,
          * depth, and motion are visible before MetalFX 4 reads them. */
         id<MTL4ComputeCommandEncoder> pre_enc = [cb computeCommandEncoder];
         if (pre_enc) {
            [pre_enc barrierAfterQueueStages:MTLStageAll
                                beforeStages:MTLStageDispatch | MTLStageBlit
                           visibilityOptions:MTL4VisibilityOptionDevice];
            [pre_enc endEncoding];
         }
         id<MTL4FXFrameInterpolator> fi = g_fg.fi;
         fi.colorTexture = real_tex;
         fi.prevColorTexture = g_fg.manages_prev_color ? nil : g_fg.prev_color;
         fi.depthTexture = g_fg.last_depth;
         fi.motionTexture = g_fg.last_motion;
         fi.outputTexture = interp_drawable.texture;
         fi.contentWidth = g_fg.in_w;
         fi.contentHeight = g_fg.in_h;
         fi.jitterOffsetX = g_fg.jitter_x;
         fi.jitterOffsetY = g_fg.jitter_y;
         fi.motionVectorScaleX = g_fg.mv_scale_x;
         fi.motionVectorScaleY = g_fg.mv_scale_y;
         fi.deltaTime = dt;
         fi.nearPlane = 0.1f;
         fi.farPlane = 1000.0f;
         fi.fieldOfView = 60.0f;
         fi.aspectRatio = (float)out_w / (float)out_h;
         fi.depthReversed = g_fg.depth_reversed ? YES : NO;
         fi.shouldResetHistory = g_fg.pending_reset ? YES : NO;
         g_fg.pending_reset = false;

         [fi encodeToCommandBuffer:cb];
         if (g_fg.manages_prev_color)
            g_fg.prev_valid = true;

         if (!g_fg.logged_once) {
            g_fg.logged_once = 1;
            fprintf(stderr,
                    "[GameBridge MetalFX4 FG] Active: MTL4FXFrameInterpolator %ux%u (depth/mv %ux%u rev=%d internalPrev=%d -> 2x frame gen)\n",
                    out_w, out_h, g_fg.in_w, g_fg.in_h,
                    g_fg.depth_reversed ? 1 : 0,
                    g_fg.manages_prev_color ? 1 : 0);
         }
      }

      /* Save current real frame into prev_color only when MetalFX requires client-managed history */
      if (!g_fg.manages_prev_color && g_fg.prev_color) {
         id<MTL4ComputeCommandEncoder> enc = [cb computeCommandEncoder];
         if (enc) {
            [enc barrierAfterQueueStages:MTLStageAll
                            beforeStages:MTLStageBlit
                       visibilityOptions:MTL4VisibilityOptionDevice];
            [enc copyFromTexture:real_tex toTexture:g_fg.prev_color];
            [enc endEncoding];
            g_fg.prev_valid = true;
         }
      }
      [cb endCommandBuffer];

      if (interp_drawable)
         [queue waitForDrawable:interp_drawable];
      if (next_seq <= 5) {
         MTL4CommitOptions *opts = [MTL4CommitOptions new];
         [opts addFeedbackHandler:^(id<MTL4CommitFeedback> fb) {
            if (fb.error) {
               fprintf(stderr, "[GameBridge MetalFX4 FG] Commit %llu error: %s\n",
                       (unsigned long long)next_seq,
                       fb.error.localizedDescription.UTF8String);
            }
         }];
         [queue commit:&cb count:1 options:opts];
      } else {
         [queue commit:&cb count:1];
      }
      g_fg.seq = next_seq;
      [queue signalEvent:g_fg.event value:next_seq];
      if (interp_drawable) {
         [queue signalDrawable:interp_drawable];
         CFTimeInterval pace_dt = (CFTimeInterval)(dt * 0.5f);
         if (pace_dt < 0.002) pace_dt = 0.002;
         if (pace_dt > 0.033) pace_dt = 0.033;
         [interp_drawable presentAfterMinimumDuration:pace_dt];
      }

      pthread_mutex_unlock(&g_mfx_lock);
   }
}
