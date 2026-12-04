/*
 * GameBridge MetalFX 4 Temporal Scaler bridge for KosmicKrisp (Metal 4).
 */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>

#include "mtl_bridge.h"
#include <pthread.h>
#include <stdio.h>
#include <string.h>

struct gb_mfx_slot {
   uint32_t max_in_w;
   uint32_t max_in_h;
   uint32_t out_w;
   uint32_t out_h;
   MTLPixelFormat color_fmt;
   MTLPixelFormat depth_fmt;
   MTLPixelFormat motion_fmt;
   MTLPixelFormat output_fmt;
   void *dev_ptr;
   id<MTL4FXTemporalScaler> scaler;
};

#define GB_MFX_SLOTS 8
static struct gb_mfx_slot g_mfx_slots[GB_MFX_SLOTS];
static uint32_t g_mfx_next_slot = 0;
static pthread_mutex_t g_mfx_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_mfx_logged_once = 0;

bool
mtl_encode_metalfx_temporal(mtl_device *dev_handle,
                            mtl_compiler *compiler_handle,
                            mtl_command_buffer *cmd_buf_handle,
                            mtl_texture *color_handle,
                            mtl_texture *depth_handle,
                            mtl_texture *motion_handle,
                            mtl_texture *output_handle,
                            uint32_t in_w, uint32_t in_h,
                            uint32_t out_w, uint32_t out_h,
                            float jitter_x, float jitter_y,
                            float mv_scale_x, float mv_scale_y,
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

      pthread_mutex_lock(&g_mfx_lock);
      id<MTL4FXTemporalScaler> scaler = nil;
      for (uint32_t i = 0; i < GB_MFX_SLOTS; i++) {
         struct gb_mfx_slot *s = &g_mfx_slots[i];
         if (s->scaler &&
             s->dev_ptr == dev_handle &&
             s->max_in_w == max_in_w && s->max_in_h == max_in_h &&
             s->out_w == out_w && s->out_h == out_h &&
             s->color_fmt == color_fmt && s->depth_fmt == depth_fmt &&
             s->motion_fmt == motion_fmt && s->output_fmt == output_fmt) {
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
         desc.autoExposureEnabled = YES;
         desc.inputContentPropertiesEnabled = YES;
         desc.inputContentMinScale = 1.0f;
         desc.inputContentMaxScale = 3.0f;

         scaler = [desc newTemporalScalerWithDevice:dev compiler:compiler];
         if (!scaler) {
            /* Fallback without dynamic inputContentProperties if format/scale rejected */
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
         s->dev_ptr = dev_handle;
         s->scaler = scaler;
         reset = true;
      }

      scaler.colorTexture = color;
      scaler.depthTexture = depth;
      scaler.motionTexture = motion;
      scaler.outputTexture = output;
      scaler.inputContentWidth = in_w;
      scaler.inputContentHeight = in_h;
      scaler.jitterOffsetX = jitter_x;
      scaler.jitterOffsetY = jitter_y;
      scaler.motionVectorScaleX = mv_scale_x;
      scaler.motionVectorScaleY = mv_scale_y;
      scaler.reset = reset ? YES : NO;
      scaler.depthReversed = depth_reversed ? YES : NO;

      [scaler encodeToCommandBuffer:cmd_buf];

      if (!g_mfx_logged_once) {
         g_mfx_logged_once = 1;
         fprintf(stderr,
                 "[GameBridge MetalFX4] Active: MTL4FXTemporalScaler %ux%u -> %ux%u (fmt=%lu/%lu/%lu/%lu)\n",
                 in_w, in_h, out_w, out_h,
                 (unsigned long)color_fmt, (unsigned long)depth_fmt,
                 (unsigned long)motion_fmt, (unsigned long)output_fmt);
      }
      pthread_mutex_unlock(&g_mfx_lock);
      return true;
   }
}
