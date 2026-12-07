/**
 * @file fbdepth.h
 * @brief Display depth switch (fb0 at 16 or 32 bpp) for the RG35XX, header only: shared by the platform layer
 *        (minui, minarch and the tools set it before creating their GL window) and the fbdepth command (ports).
 *
 * The display controller scans fb0 at the depth set here, and the GPU renders the app's window in that format, so a
 * 16-bit app shows its pixels without any conversion and halves the display's memory traffic (the cause of the
 * "fifo underflow" screen shift), and a 32-bit app keeps full colour.
 *
 * A switch is only safe between apps, with no GL client alive, and only with the patched GPU module
 * (tools/patch_pvrsrvkm_reinit.py): its display driver re-reads the fb format when the display is opened again.
 * With the vendor module the GPU would keep rendering 32-bit into a 16-bit screen, so fbdepth_set() checks the
 * module's marker and refuses (returns the current depth). It also refuses while any other process has the GPU open.
 */
#ifndef FBDEPTH_H
#define FBDEPTH_H

#include <dirent.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define FBDEPTH_DEVICE "/dev/fb0"
#define FBDEPTH_GPU_NODE "/dev/dri/card0"
#define FBDEPTH_MODULE_NOTE "/sys/module/pvrsrvkm/notes/.note.gnu.build-id"
#define FBDEPTH_MODULE_PARAM "/sys/module/pvrsrvkm/parameters/fb_reinit" /* source-built driver, also built in */
#define FBDEPTH_SAVED32 "/tmp/fbdepth.32" /* the boot 32 bpp mode, saved the first time 32 is left */

/** @brief The marker patch_pvrsrvkm_reinit.py puts at the end of the module's build-id. */
static const unsigned char fbdepth_marker[4] = { 0x16, 0x32, 0xbb, 0x01 };

/**
 * @brief Whether the GPU driver re-reads the fb format: the source-built driver's fb_reinit parameter (kernel
 *        patch 0025, module or built in, the only signal when built in), or the patched module's build-id marker.
 * @return 1 if so, 0 otherwise (vendor module, or no driver).
 */
static inline int fbdepth_module_ok(void)
{
	unsigned char note[64];
	FILE* f = fopen(FBDEPTH_MODULE_PARAM, "r");
	if (f) {
		int on = fgetc(f) == '1';
		fclose(f);
		if (on) return 1;
	}
	f = fopen(FBDEPTH_MODULE_NOTE, "rb");
	if (!f) return 0;
	size_t n = fread(note, 1, sizeof(note), f);
	fclose(f);
	return n >= 4 && !memcmp(note + n - 4, fbdepth_marker, 4);
}

/**
 * @brief Whether a process other than this one has the GPU open (a GL client is alive).
 * @return The first such pid, or 0.
 */
static inline int fbdepth_gpu_user(void)
{
	DIR* proc = opendir("/proc");
	if (!proc) return 0;
	const int self = getpid();
	struct dirent* p;
	int found = 0;
	while (!found && (p = readdir(proc))) {
		const int pid = atoi(p->d_name);
		if (pid <= 0 || pid == self) continue;
		char path[64];
		snprintf(path, sizeof(path), "/proc/%d/fd", pid);
		DIR* fds = opendir(path);
		if (!fds) continue;
		struct dirent* fd;
		while ((fd = readdir(fds))) {
			char link[320], target[64];
			snprintf(link, sizeof(link), "%s/%s", path, fd->d_name);
			ssize_t len = readlink(link, target, sizeof(target) - 1);
			if (len <= 0) continue;
			target[len] = 0;
			if (!strcmp(target, FBDEPTH_GPU_NODE)) { found = pid; break; }
		}
		closedir(fds);
	}
	closedir(proc);
	return found;
}

/**
 * @brief The current fb0 depth.
 * @return 16 or 32 (bits per pixel), or 0 if fb0 can't be read.
 */
static inline int fbdepth_get(void)
{
	struct fb_var_screeninfo var;
	int fd = open(FBDEPTH_DEVICE, O_RDONLY);
	if (fd < 0) return 0;
	int r = ioctl(fd, FBIOGET_VSCREENINFO, &var);
	close(fd);
	return r ? 0 : (int)var.bits_per_pixel;
}

/**
 * @brief Sets fb0 to 16 (RGB565) or 32 bpp, if it is safe now. The shown screen is panned to the top and cleared to
 *        black first (zero is black in both formats), so the switch shows black, not the old picture misread.
 *        Leaving 32 bpp saves the boot 32-bit mode to FBDEPTH_SAVED32; returning to 32 restores it.
 * @param bpp 16 or 32.
 * @param why When not NULL, set to a short reason if the depth was not changed (NULL string if it was, or already
 *        was that depth).
 * @return The depth fb0 has afterwards (the requested one, or the unchanged current one).
 */
static inline int fbdepth_set(int bpp, const char** why)
{
	struct fb_var_screeninfo var;
	struct fb_fix_screeninfo fix;
	if (why) *why = NULL;
	if (bpp != 16 && bpp != 32) { if (why) *why = "depth must be 16 or 32"; return fbdepth_get(); }
	int fd = open(FBDEPTH_DEVICE, O_RDWR);
	if (fd < 0) { if (why) *why = "can't open fb0"; return 0; }
	if (ioctl(fd, FBIOGET_VSCREENINFO, &var) || ioctl(fd, FBIOGET_FSCREENINFO, &fix)) {
		close(fd);
		if (why) *why = "can't read fb0";
		return 0;
	}
	const int cur = (int)var.bits_per_pixel;
	if (cur == bpp) { close(fd); return cur; }
	if (!fbdepth_module_ok()) { close(fd); if (why) *why = "GPU module without the re-init patch"; return cur; }
	if (fbdepth_gpu_user()) { close(fd); if (why) *why = "another process has the GPU open"; return cur; }

	if (cur == 32 && access(FBDEPTH_SAVED32, F_OK)) {
		FILE* f = fopen(FBDEPTH_SAVED32, "wb");
		if (f) { fwrite(&var, sizeof(var), 1, f); fclose(f); }
	}

	/* the top screen, black: what is shown during and right after the switch */
	var.xoffset = var.yoffset = 0;
	ioctl(fd, FBIOPAN_DISPLAY, &var);
	const size_t clear = (size_t)var.xres * var.yres * 4;   /* the top screen at 32 bpp covers it at 16 too */
	if (clear <= fix.smem_len) {
		void* mem = mmap(NULL, clear, PROT_WRITE, MAP_SHARED, fd, 0);
		if (mem != MAP_FAILED) { memset(mem, 0, clear); munmap(mem, clear); }
	}

	struct fb_var_screeninfo want = var;
	FILE* saved = bpp == 32 ? fopen(FBDEPTH_SAVED32, "rb") : NULL;
	struct fb_var_screeninfo boot;
	if (saved && fread(&boot, sizeof(boot), 1, saved) == 1 && boot.bits_per_pixel == 32) {
		want.red = boot.red; want.green = boot.green; want.blue = boot.blue; want.transp = boot.transp;
	} else if (bpp == 32) {   /* owlfb XRGB32, the boot mode (red 8@16 green 8@8 blue 8@0 transp 0@24) */
		want.red = (struct fb_bitfield){ 16, 8, 0 }; want.green = (struct fb_bitfield){ 8, 8, 0 };
		want.blue = (struct fb_bitfield){ 0, 8, 0 }; want.transp = (struct fb_bitfield){ 24, 0, 0 };
	} else {                  /* owlfb RGB16 = RGB565 */
		want.red = (struct fb_bitfield){ 11, 5, 0 }; want.green = (struct fb_bitfield){ 5, 6, 0 };
		want.blue = (struct fb_bitfield){ 0, 5, 0 }; want.transp = (struct fb_bitfield){ 0, 0, 0 };
	}
	if (saved) fclose(saved);
	want.bits_per_pixel = bpp;
	want.nonstd = 0;
	want.xoffset = want.yoffset = 0;
	want.activate = FB_ACTIVATE_NOW | FB_ACTIVATE_FORCE;
	ioctl(fd, FBIOPUT_VSCREENINFO, &want);
	int now = ioctl(fd, FBIOGET_VSCREENINFO, &var) ? 0 : (int)var.bits_per_pixel;
	close(fd);
	if (now != bpp && why) *why = "fb0 refused the depth";
	return now;
}

#endif /* FBDEPTH_H */
