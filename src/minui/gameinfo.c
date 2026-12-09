#include "gameinfo.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GI_MAX_BYTES 4096

static int utf8_char_len(unsigned char c) {
    if (c < 0x80) return 1;
    if ((c & 0xE0) == 0xC0) return 2;
    if ((c & 0xF0) == 0xE0) return 3;
    if ((c & 0xF8) == 0xF0) return 4;
    return 1;
}

static size_t clamp_utf8_len(const char* s, size_t max_bytes) {
    size_t len = strlen(s);
    if (len <= max_bytes) return len;
    size_t i = max_bytes;
    while (i > 0 && (((unsigned char)s[i]) & 0xC0) == 0x80) {
        i--;
    }
    return i;
}

static int add_line(char*** lines, int* count, int* cap, const char* start, size_t len) {
    if (*count >= *cap) {
        int ncap = (*cap == 0) ? 32 : (*cap * 2);
        char** nl = realloc(*lines, (size_t)ncap * sizeof(char*));
        if (!nl) return -1;
        *lines = nl;
        *cap = ncap;
    }
    char* copy = malloc(len + 1);
    if (!copy) return -1;
    memcpy(copy, start, len);
    copy[len] = '\0';
    (*lines)[(*count)++] = copy;
    return 0;
}

void GI_freeWrappedLines(char** lines, int count) {
    if (!lines) return;
    for (int i = 0; i < count; i++) free(lines[i]);
    free(lines);
}

int GI_wrapText(const char* utf8, int max_px, GI_MeasureFn measure, void* ctx, char*** out_lines, int* out_count) {
    *out_lines = NULL;
    *out_count = 0;
    if (!utf8 || !utf8[0] || max_px <= 0 || !measure) return 0;

    size_t clamped = clamp_utf8_len(utf8, GI_MAX_BYTES);
    char* buf = malloc(clamped + 1);
    if (!buf) return -1;

    // Normalize CRLF -> LF
    size_t j = 0;
    for (size_t i = 0; i < clamped; i++) {
        if (utf8[i] == '\r' && i + 1 < clamped && utf8[i + 1] == '\n') continue;
        buf[j++] = utf8[i];
    }
    buf[j] = '\0';

    char** lines = NULL;
    int count = 0, cap = 0;

    char* p = buf;
    while (*p) {
        char* nl = strchr(p, '\n');
        size_t para_len = nl ? (size_t)(nl - p) : strlen(p);
        if (para_len == 0) {
            if (add_line(&lines, &count, &cap, "", 0) != 0) goto err;
            if (!nl) break;
            p = nl + 1;
            continue;
        }

        size_t pos = 0;
        while (pos < para_len) {
            while (pos < para_len && p[pos] == ' ') pos++;
            if (pos >= para_len) break;

            size_t line_start = pos;
            size_t last_fit = pos;
            size_t last_space_fit = 0;
            int has_space = 0;

            size_t cur = pos;
            while (cur < para_len) {
                int clen = utf8_char_len((unsigned char)p[cur]);
                if (cur + (size_t)clen > para_len) clen = (int)(para_len - cur);
                size_t next = cur + (size_t)clen;

                char saved = p[next];
                p[next] = '\0';
                int w = measure(p + line_start, ctx);
                p[next] = saved;

                if (w > max_px) break;
                last_fit = next;
                if (p[cur] == ' ') {
                    last_space_fit = cur;
                    has_space = 1;
                }
                cur = next;
            }

            if (last_fit == line_start) {
                // Ensure progress even if a single glyph exceeds max_px
                int clen = utf8_char_len((unsigned char)p[line_start]);
                if (line_start + (size_t)clen > para_len) clen = (int)(para_len - line_start);
                last_fit = line_start + (size_t)clen;
            } else if (last_fit < para_len && has_space && last_space_fit > line_start) {
                last_fit = last_space_fit;
            }

            size_t out_len = last_fit - line_start;
            while (out_len > 0 && p[line_start + out_len - 1] == ' ') out_len--;
            if (add_line(&lines, &count, &cap, p + line_start, out_len) != 0) goto err;
            pos = last_fit;
        }

        if (!nl) break;
        p = nl + 1;
    }

    free(buf);
    *out_lines = lines;
    *out_count = count;
    return 0;

err:
    free(buf);
    GI_freeWrappedLines(lines, count);
    return -1;
}

#ifndef HOST_TEST
#include <msettings.h>
#include "defines.h"
#include "i18n.h"

static struct {
    int open;
    char title[256];
    char sys_tag[64];
    GFX_Image* thumb;
    GFX_Image dim_img;
    int has_dim;
    char** lines;
    int line_count;
    int scroll;
    int visible_rows;
} gi;

static int sdl_measure(const char* utf8, void* ctx) {
    (void)ctx;
    int w = 0, h = 0;
    TTF_SizeUTF8(font.small, utf8, &w, &h);
    return w;
}

int GI_isOpen(void) {
    return gi.open;
}

void GI_close(void) {
    if (gi.has_dim) {
        GFX_freeImage(&gi.dim_img);
        gi.has_dim = 0;
    }
    GI_freeWrappedLines(gi.lines, gi.line_count);
    memset(&gi, 0, sizeof(gi));
}

int GI_open(const char* title, const char* sys_tag, const char* txt_path, GFX_Image* thumb_or_null) {
    GI_close();
    if (!txt_path) return 0;

    FILE* f = fopen(txt_path, "rb");
    if (!f) return 0;

    char* buf = malloc(GI_MAX_BYTES + 1);
    if (!buf) {
        fclose(f);
        return 0;
    }
    size_t n = fread(buf, 1, GI_MAX_BYTES, f);
    fclose(f);
    buf[n] = '\0';
    if (n == 0) {
        free(buf);
        return 0;
    }

    snprintf(gi.title, sizeof(gi.title), "%s", title ? title : "");
    snprintf(gi.sys_tag, sizeof(gi.sys_tag), "%s", sys_tag ? sys_tag : "");
    gi.thumb = thumb_or_null;

    int pad = SCALE1(PADDING);
    int left_w = gi.thumb ? (gi.thumb->w + SCALE1(BUTTON_MARGIN * 2)) : 0;
    int text_w = FIXED_WIDTH - (pad * 2) - left_w;
    if (text_w < SCALE1(100)) text_w = FIXED_WIDTH - (pad * 2);

    GI_wrapText(buf, text_w, sdl_measure, NULL, &gi.lines, &gi.line_count);
    free(buf);

    int header_h = SCALE1(PILL_SIZE + PADDING * 2);
    int footer_h = SCALE1(PILL_SIZE + PADDING);
    int body_h = FIXED_HEIGHT - header_h - footer_h;
    int line_h = TTF_FontHeight(font.small) + SCALE1(2);
    gi.visible_rows = line_h > 0 ? (body_h / line_h) : 8;
    if (gi.visible_rows < 1) gi.visible_rows = 1;
    gi.scroll = 0;

    SDL_Surface* dim = SDL_CreateRGBSurfaceWithFormat(0, FIXED_WIDTH, FIXED_HEIGHT, 32, SDL_PIXELFORMAT_ABGR8888);
    if (dim) {
        SDL_FillRect(dim, NULL, SDL_MapRGBA(dim->format, 0, 0, 0, 224));
        gi.dim_img = GFX_loadImage(dim);
        gi.has_dim = 1;
        SDL_FreeSurface(dim);
    }

    gi.open = 1;
    return 1;
}

int GI_input(int* launch_requested) {
    if (launch_requested) *launch_requested = 0;
    if (!gi.open) return 0;

    int max_scroll = gi.line_count - gi.visible_rows;
    if (max_scroll < 0) max_scroll = 0;

    if (PAD_justPressed(BTN_B) || PAD_justPressed(BTN_Y)) {
        GI_close();
        return 1;
    }
    if (PAD_justPressed(BTN_A)) {
        GI_close();
        if (launch_requested) *launch_requested = 1;
        return 1;
    }
    if (PAD_justRepeated(BTN_UP)) {
        if (gi.scroll > 0) { gi.scroll--; return 1; }
    } else if (PAD_justRepeated(BTN_DOWN)) {
        if (gi.scroll < max_scroll) { gi.scroll++; return 1; }
    } else if (PAD_justRepeated(BTN_L1)) {
        int prev = gi.scroll;
        gi.scroll -= gi.visible_rows;
        if (gi.scroll < 0) gi.scroll = 0;
        if (gi.scroll != prev) return 1;
    } else if (PAD_justRepeated(BTN_R1)) {
        int prev = gi.scroll;
        gi.scroll += gi.visible_rows;
        if (gi.scroll > max_scroll) gi.scroll = max_scroll;
        if (gi.scroll != prev) return 1;
    }
    return 0;
}

void GI_draw(SDL_Surface* screen, int show_setting) {
    if (!gi.open) return;

    if (gi.has_dim) {
        GFX_blitImage(&gi.dim_img, NULL, screen, &(SDL_Rect){0, 0});
    }

    int pad = SCALE1(PADDING);
    int ow = GFX_blitHardwareGroup(screen, show_setting);
    int title_max_w = screen->w - (pad * 2) - ow - SCALE1(BUTTON_MARGIN);

    // Header pill with game title
    GFX_Text t_title = GFX_renderText(font.large, gi.title, COLOR_BLACK);
    int pill_w = MIN(title_max_w, t_title.w + SCALE1(BUTTON_PADDING * 2));
    GFX_blitPill(ASSET_WHITE_PILL, screen, &(SDL_Rect){pad, pad, pill_w, SCALE1(PILL_SIZE)});
    SDL_Rect t_clip = {0, 0, pill_w - SCALE1(BUTTON_PADDING * 2), t_title.h};
    GFX_blitRenderedText(&t_title, &t_clip, screen, pad + SCALE1(BUTTON_PADDING), pad + SCALE1(4));

    int body_y = pad + SCALE1(PILL_SIZE + PADDING);
    int text_x = pad;
    if (gi.thumb) {
        GFX_blitImage(gi.thumb, NULL, screen, &(SDL_Rect){pad, body_y});
        text_x = pad + gi.thumb->w + SCALE1(BUTTON_MARGIN * 2);
    }

    int line_h = TTF_FontHeight(font.small) + SCALE1(2);
    int end = gi.scroll + gi.visible_rows;
    if (end > gi.line_count) end = gi.line_count;
    for (int i = gi.scroll, row = 0; i < end; i++, row++) {
        if (!gi.lines[i][0]) continue;
        GFX_Text lt = GFX_renderText(font.small, gi.lines[i], COLOR_LIGHT_TEXT);
        SDL_Rect lc = {0, 0, screen->w - text_x - pad, lt.h};
        GFX_blitRenderedText(&lt, &lc, screen, text_x, body_y + row * line_h);
    }

    if (gi.scroll > 0) {
        GFX_Text up = GFX_renderText(font.small, "^", COLOR_GRAY);
        GFX_blitRenderedText(&up, NULL, screen, screen->w - pad - up.w, body_y);
    }
    if (end < gi.line_count) {
        GFX_Text dn = GFX_renderText(font.small, "v", COLOR_GRAY);
        GFX_blitRenderedText(&dn, NULL, screen, screen->w - pad - dn.w, screen->h - SCALE1(PILL_SIZE + PADDING) - dn.h);
    }

    if (show_setting && !GetHDMI()) {
        GFX_blitHardwareHints(screen, show_setting);
    }
    GFX_blitButtonGroup((char*[]){"B", (char*)T(STR_BACK), "A", (char*)T(STR_PLAY), NULL}, 1, screen, 1);
}
#endif
