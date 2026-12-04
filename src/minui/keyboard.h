#ifndef KEYBOARD_H
#define KEYBOARD_H

#include "sdl.h"

// The on-screen keyboard (the RetroAchievements tool's): three pages of
// 4 x 10 keys and a row of four wide ones. Collections names its lists with
// it, the Quick Menu types WiFi names and passwords.

// KB_SET_NAME: a file name (no / \ : * ? " < > | nor '.'), capitals by
// themselves at the start of each word. KB_SET_TEXT: every printable ASCII
// character, no automatic capitals (passwords, network names).
enum { KB_SET_NAME, KB_SET_TEXT };

// KB_input's answer: nothing it knows, a key moved or typed, OK/START, B on
// an empty text
enum { KB_NONE, KB_MOVED, KB_DONE, KB_CANCEL };

#define KB_TEXT_SIZE 256

typedef struct {
    char text[KB_TEXT_SIZE];
    int set; // KB_SET_*
    int max_chars; // utf-8 characters
    int page, row, col; // row 4 is the wide keys
    int auto_caps; // the capitals page was put up by itself, not chosen
} KB;

void KB_open(KB* kb, int set, int max_chars, const char* text);
int KB_input(KB* kb);
// the text on a field at field_y, the keys below it down to the hints
void KB_draw(KB* kb, SDL_Surface* dst, int field_y);
// the hints' labels: L1's page, B's action
const char* KB_caseLabel(KB* kb);
int KB_empty(KB* kb);

#endif
