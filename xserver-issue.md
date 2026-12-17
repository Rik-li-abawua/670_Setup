<!-- Not posted yet. To post: https://gitlab.freedesktop.org/xorg/xserver/-/issues/new
     (a gitlab.freedesktop.org account; X.org takes no issues on GitHub).
     Title: the "# " line below, without the "# ".
     Description: everything from "## Setup" to the end of this file.
     Checked against master on 2026-12-17; the patch applies there but is
     untested: X wasn't rebuilt on this machine. -->

# modesetting: reverse PRIME sink removes the framebuffer another CRTC is scanning out

## Setup

- xserver 21.1.12 (Ubuntu 24.04, 2:21.1.12-1ubuntu1.9). The code involved is
  the same in master (checked 2026-12-17; master's `drmmode_crtc_get_fb_id()`
  only gained a TearFree branch).
- Source: NVIDIA proprietary 570 (GTX 1660 Ti). Sink Output: modesetting with
  glamor on nouveau (GTX 670, GK104), so `reverse_prime_offload_mode` is TRUE.
  Kernel 6.8.
- Three outputs on the sink.

## What happens

After an output on the sink is re-set, another output on the sink keeps its
mode and signal but goes black. `DRM_IOCTL_MODE_GETCRTC` on that CRTC shows a
valid mode with `fb_id 0`, and its primary plane has no framebuffer. On nouveau,
the hardware cursor then shows on top of uncleared VRAM ("static"), because
`head507d_core_calc` falls back to VRAM offset 0 when only the cursor is
visible. Windows on that output never appear.

It reproduces every time: with two or more sink outputs on, change the mode of
any sink output except the one that was set last. The output that was set last
loses its picture.

## Cause

1. In reverse-PRIME offload mode, `drmmode_crtc_get_fb_id()` leaves `*fb_id` at
   0, so every `drmmode_set_mode_major()` on a sink CRTC imports a new
   framebuffer for the shared `front_bo` and overwrites `drmmode->fb_id`. Each
   CRTC ends up scanning out its own framebuffer id. `drmmode->fb_id` is
   whichever one was made last.
2. When a CRTC's scanout pixmap is detached (every RandR set of that CRTC goes
   through `RRCrtcDetachScanoutPixmap`), `drmmode_set_target_scanout_pixmap_gpu()`
   calls `drmModeRmFB(drmmode->fb_id)`. That id usually belongs to a different,
   still-active CRTC. The kernel's `drm_framebuffer_remove()` then disables that
   CRTC's primary plane (atomic drivers keep the CRTC on).

Side effects:
- The old framebuffer ids are never removed. After a resize, they keep the old
  front buffer alive.
- `randr: falling back to unsynchronized pixmap sharing` is logged only on an
  output's first setup, so these later re-sets leave nothing in the log.

## Untested fix (against master)

Share one framebuffer id for `front_bo` among all sink CRTCs, and don't remove
it on detach. `drmmode_xf86crtc_resize()` already replaces it, and
`drmmode_free_bos()` already removes it.

```diff
--- a/hw/xfree86/drivers/modesetting/drmmode_display.c
+++ b/hw/xfree86/drivers/modesetting/drmmode_display.c
@@ -641,8 +641,12 @@
                 msGetPixmapPriv(drmmode, drmmode_crtc->prime_pixmap);
             *fb_id = ppriv->fb_id;
             *x = 0;
-        } else
+        } else {
+            /* One fb for front_bo, shared by every sink CRTC: imported
+             * below if there is none yet. */
+            *fb_id = drmmode->fb_id;
             *x = drmmode_crtc->prime_pixmap_x;
+        }
         *y = 0;
     }
     else if (trf->buf[trf->back_idx ^ 1].px) {
@@ -1967,10 +1971,8 @@
 
     if (*target) {
         PixmapStopDirtyTracking(&(*target)->drawable, screenpix);
-        if (drmmode->fb_id) {
-            drmModeRmFB(drmmode->fd, drmmode->fb_id);
-            drmmode->fb_id = 0;
-        }
+        /* Keep drmmode->fb_id: other sink CRTCs may still scan it out.
+         * drmmode_xf86crtc_resize() and drmmode_free_bos() remove it. */
         drmmode_crtc->prime_pixmap_x = 0;
         *target = NULL;
     }
```

## Related, same function

When adding a sink output changes the total width,
`drmmode_set_target_scanout_pixmap_gpu()` calls `drmmode_xf86crtc_resize()`,
which clears the new front buffer. The dirty-tracking entries of the sink's
other CRTCs aren't damaged again, though, so those outputs stay black until
something redraws them. During the same resize, the CRTC being attached is
still enabled with `prime_pixmap == NULL`. It gets re-set at its screen
position (`crtc->x`, e.g. 7200) into the narrower sink buffer, which fails with
`failed to set mode` before the real set succeeds.

Workaround used here: change the dark output to a mode of a different width and
back (the resize re-sets every enabled sink CRTC), then run `xrefresh`.
