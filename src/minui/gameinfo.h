#ifndef __GAMEINFO_H__
#define __GAMEINFO_H__

#ifndef HOST_TEST
#include "api.h"
#endif

// Callback used by GI_wrapText to measure pixel width of a UTF-8 string.
typedef int (*GI_MeasureFn)(const char* utf8, void* ctx);

// Pure testable UTF-8 word-wrapping helper (clamps input to <= 4096 bytes on
// valid UTF-8 boundaries, normalizes CRLF -> LF, and splits long tokens).
// Caller owns *out_lines and must free via GI_freeWrappedLines().
int GI_wrapText(const char* utf8, int max_px, GI_MeasureFn measure, void* ctx, char*** out_lines, int* out_count);
void GI_freeWrappedLines(char** lines, int count);

#ifndef HOST_TEST
int GI_isOpen(void);
int GI_open(const char* title, const char* sys_tag, const char* txt_path, GFX_Image* thumb_or_null);
int GI_input(int* launch_requested);
void GI_draw(SDL_Surface* screen, int show_setting);
void GI_close(void);
#endif

#endif
