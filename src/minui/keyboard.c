#include <stdio.h>
#include <string.h>

#include "defines.h"
#include "api.h"
#include "i18n.h"
#include "keyboard.h"

#define KB_ROWS 4
#define KB_COLS 10
#define KB_PAGES 3
#define KB_WIDE 4
enum { KB_LOWER, KB_UPPER, KB_SYMBOLS };

// No / \ : * ? " < > |, so a list's name can go through any computer; no '.',
// which getDisplayName would take for an extension
static const char* kb_names[KB_PAGES][KB_ROWS] = {
    {"1234567890", "qwertyuiop", "asdfghjkl@", "zxcvbnm&_-"},
    {"1234567890", "QWERTYUIOP", "ASDFGHJKL@", "ZXCVBNM&_-"},
    {"1234567890", "áéíóúüñç¡¿", "!#$%&'()+,", "-;=@[]_{}~"},
};
// every printable ASCII character: the symbols page has the 32 that are
// not letters or digits, and the accents
static const char* kb_text[KB_PAGES][KB_ROWS] = {
    {"1234567890", "qwertyuiop", "asdfghjkl@", "zxcvbnm.-_"},
    {"1234567890", "QWERTYUIOP", "ASDFGHJKL@", "ZXCVBNM.-_"},
    {"!\"#$%&'()*", "+,-./:;<=>", "?@[\\]^_`{|", "}~áéíóúñüç"},
};
static const char* kb_next[KB_PAGES] = {"ABC", "#+=", "abc"}; // the page X goes to

// the key in a row: its col-th utf-8 character
static const char* kb_key(KB* kb, int row, int col, char* out) {
    const char* s = (kb->set == KB_SET_TEXT ? kb_text : kb_names)[kb->page][row];
    while (*s && col--) {
        s++;
        while ((*s & 0xC0) == 0x80) s++;
    }
    int n = 1;
    while ((s[n] & 0xC0) == 0x80) n++;
    memcpy(out, s, n);
    out[n] = '\0';
    return out;
}

static int kb_chars(const char* s) {
    int n = 0;
    for (; *s; s++) n += (*s & 0xC0) != 0x80;
    return n;
}

// Capitals by themselves at the start of each word, as a phone does: the
// first letter and the one after a space come up on the capitals page, which
// goes back to small letters once one is typed. Capitals chosen by hand (L1)
// stay until changed; the symbols page is never switched away from. Names
// only: a password's case is the user's.
static void kb_autoCaps(KB* kb) {
    if (kb->set != KB_SET_NAME) return;
    int n = strlen(kb->text);
    int word_start = n == 0 || kb->text[n - 1] == ' ';
    if (word_start && kb->page == KB_LOWER) {
        kb->page = KB_UPPER;
        kb->auto_caps = 1;
    }
    else if (!word_start && kb->auto_caps && kb->page == KB_UPPER) {
        kb->page = KB_LOWER;
        kb->auto_caps = 0;
    }
}

static void kb_type(KB* kb, const char* key) {
    if (kb_chars(kb->text) >= kb->max_chars) return;
    if (strlen(kb->text) + strlen(key) >= sizeof(kb->text)) return;
    strcat(kb->text, key);
    kb_autoCaps(kb);
}

static void kb_backspace(KB* kb) {
    int n = strlen(kb->text);
    if (!n) return;
    do n--; while (n > 0 && (kb->text[n] & 0xC0) == 0x80);
    kb->text[n] = '\0';
    kb_autoCaps(kb);
}

// a page picked by hand: L1 between small letters and capitals, X (or the
// first wide key) round all three
static void kb_setPage(KB* kb, int page) {
    kb->page = page;
    kb->auto_caps = 0;
}

void KB_open(KB* kb, int set, int max_chars, const char* text) {
    memset(kb, 0, sizeof(*kb));
    kb->set = set;
    kb->max_chars = max_chars;
    if (text) snprintf(kb->text, sizeof(kb->text), "%s", text);
    kb->page = KB_LOWER;
    kb_autoCaps(kb); // a name's first letter: a capital
    kb->row = 1; // on the q
    kb->col = 0;
}

int KB_empty(KB* kb) {
    return !kb->text[0];
}

const char* KB_caseLabel(KB* kb) {
    return kb->page == KB_UPPER ? "abc" : "ABC";
}

int KB_input(KB* kb) {
    int* row = &kb->row;
    int* col = &kb->col;
    if (PAD_justPressed(BTN_START)) return KB_DONE;
    else if (PAD_justPressed(BTN_B) && !kb->text[0]) return KB_CANCEL; // nothing typed: B is back
    else if (PAD_justRepeated(BTN_B) && kb->text[0]) kb_backspace(kb);
    else if (PAD_justPressed(BTN_X)) kb_setPage(kb, (kb->page + 1) % KB_PAGES);
    else if (PAD_justPressed(BTN_L1)) kb_setPage(kb, kb->page == KB_LOWER ? KB_UPPER : KB_LOWER);
    else if (PAD_justRepeated(BTN_UP)) {
        if (*row == KB_ROWS) {
            *row = KB_ROWS - 1;
            *col = *col * KB_COLS / KB_WIDE + 1;
            if (*col > KB_COLS - 1) *col = KB_COLS - 1;
        }
        else if (*row == 0) {
            *row = KB_ROWS;
            *col = *col * KB_WIDE / KB_COLS;
        }
        else *row -= 1;
    }
    else if (PAD_justRepeated(BTN_DOWN)) {
        if (*row == KB_ROWS - 1) {
            *row = KB_ROWS;
            *col = *col * KB_WIDE / KB_COLS;
        }
        else if (*row == KB_ROWS) {
            *row = 0;
            *col = *col * KB_COLS / KB_WIDE + 1;
            if (*col > KB_COLS - 1) *col = KB_COLS - 1;
        }
        else *row += 1;
    }
    else if (PAD_justRepeated(BTN_LEFT) || PAD_justRepeated(BTN_RIGHT)) {
        int n = *row == KB_ROWS ? KB_WIDE : KB_COLS;
        *col = (*col + (PAD_justRepeated(BTN_LEFT) ? n - 1 : 1)) % n;
    }
    else if (PAD_justRepeated(BTN_A)) {
        char key[8];
        if (*row < KB_ROWS) kb_type(kb, kb_key(kb, *row, *col, key));
        else if (!PAD_justPressed(BTN_A)) return KB_NONE; // the wide keys don't repeat
        else if (*col == 0) kb_setPage(kb, (kb->page + 1) % KB_PAGES);
        else if (*col == 1) kb_type(kb, " ");
        else if (*col == 2) kb_backspace(kb);
        else return KB_DONE;
    }
    else return KB_NONE;
    return KB_MOVED;
}

#define KB_GAP 2
#define KB_KEY_H SCALE1(BUTTON_SIZE)
static void kb_drawKey(SDL_Surface* dst, int x, int y, int w, const char* label, int on) {
    GFX_blitPill(on ? ASSET_BUTTON : ASSET_OPTION, dst, &(SDL_Rect){x, y, w, KB_KEY_H});
    GFX_Text text = GFX_renderText(font.small, label, on ? COLOR_BLACK : COLOR_WHITE);
    GFX_blitRenderedText(&text, NULL, dst, x + (w - text.w) / 2, y + (KB_KEY_H - text.h) / 2);
}

void KB_draw(KB* kb, SDL_Surface* dst, int field_y) {
    // the text so far, on a dark pill across the screen; a long one shows its end
    int field_w = dst->w - SCALE1(PADDING * 2);
    GFX_blitPill(ASSET_DARK_GRAY_PILL, dst, &(SDL_Rect){SCALE1(PADDING), field_y, field_w, SCALE1(PILL_SIZE)});
    char shown[sizeof(kb->text) + 2];
    snprintf(shown, sizeof(shown), "%s_", kb->text);
    GFX_Text text = GFX_renderText(font.large, shown, COLOR_WHITE);
    int room = field_w - SCALE1(BUTTON_PADDING * 2);
    SDL_Rect clip = {text.w > room ? text.w - room : 0, 0, text.w > room ? room : text.w, text.h};
    GFX_blitRenderedText(&text, &clip, dst, SCALE1(PADDING + BUTTON_PADDING), field_y + SCALE1(4));

    // the keys, between the field and the hints
    int grid_w = dst->w - SCALE1(PADDING * 2);
    int key_w = (grid_w - SCALE1(KB_GAP) * (KB_COLS - 1)) / KB_COLS;
    grid_w = key_w * KB_COLS + SCALE1(KB_GAP) * (KB_COLS - 1);
    int x0 = (dst->w - grid_w) / 2;
    int pitch = KB_KEY_H + SCALE1(KB_GAP);
    int hints_y = dst->h - SCALE1(PADDING + PILL_SIZE);
    int top = field_y + SCALE1(PILL_SIZE);
    int y0 = top + (hints_y - top - (pitch * (KB_ROWS + 1) - SCALE1(KB_GAP))) / 2;
    char key[8];
    for (int r = 0; r < KB_ROWS; r++)
        for (int c = 0; c < KB_COLS; c++)
            kb_drawKey(dst, x0 + c * (key_w + SCALE1(KB_GAP)), y0 + r * pitch, key_w,
                       kb_key(kb, r, c, key), kb->row == r && kb->col == c);
    const char* wide[KB_WIDE] = {kb_next[kb->page], T(STR_KB_SPACE), T(STR_KB_DEL), T(STR_KB_OK)};
    int wide_w = (grid_w - SCALE1(KB_GAP) * (KB_WIDE - 1)) / KB_WIDE;
    for (int c = 0; c < KB_WIDE; c++)
        kb_drawKey(dst, x0 + c * (wide_w + SCALE1(KB_GAP)), y0 + KB_ROWS * pitch, wide_w, wide[c],
                   kb->row == KB_ROWS && kb->col == c);
}
