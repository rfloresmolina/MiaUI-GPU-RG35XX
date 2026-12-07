#ifndef __NEKOBIT_EVENTS_H__
#define __NEKOBIT_EVENTS_H__

/**
 * @file nekobit_events.h
 * @brief The journal native apps (NekoReader, NekoChess) tell NekoBit what
 *        happened through: facts, never points.
 *
 * An app appends one signed NB_AppEvent per milestone ("ending X of book Y
 * found", "puzzle Z solved") to NB_TMP_EVENTS, a tmpfs file, with a single
 * write(). The next minui settles the journal (nekobit.c): it checks each
 * record's signature, pays what has never been paid through NekoBit's paid
 * ledger (repeatable rewards only when the app's own budget allows them),
 * and deletes the journal. The rules (how much XP, how often) live only in minui, so apps
 * never compute XP and can't disagree with it.
 *
 * Nothing here writes to the SD card: at power-off NB_flushToCard() (in
 * nekobit_store.h, called by every MinUI binary and by both apps) copies the
 * journal to the card, and the next boot settles it, saves NekoBit's state
 * to the card and removes it.
 *
 * Header only and libc only, like nekobit_store.h, so an app needs nothing
 * but this include.
 */

#include <stddef.h>
#include "nekobit_store.h"

#define NB_EVENT_MAGIC   0x5645424e // "NBEV"
#define NB_EVENT_VERSION 1
#define NB_EVENT_LABEL   88
#define NB_EVENTS_MAX    256 // records in one journal; an app stops appending past it

/** App ids. A record from an app minui doesn't know is ignored. */
enum {
    NB_APP_READER = 1,
    NB_APP_CHESS = 2,
};

/**
 * NekoReader kinds (.cyoa gamebooks). `key` is a content key (NB_keyStr), so
 * renaming, copying or deleting a book's save never pays twice. Every
 * NekoReader record's `c` is the book's size, NB_RD_SIZE(): minui pays nothing
 * for a draft-sized book and scales endings and masteries by size.
 */
enum {
    NB_RD_ENDING = 1,    ///< a victory reached (every time). key = book ^ node; a = decisions actually read on the way;
                         ///< b = the book's key's low 32 bits (NB_RD_BOOK32), for "find an ending in this book" missions
    NB_RD_DEATH = 2,     ///< a death ending. key = book: only the first in each book pays
    NB_RD_PAGE = 3,      ///< a special page unlocked. key = book ^ page
    NB_RD_ITEM = 4,      ///< an item picked up. key = book; a = distinct items of this book so far (1-based)
    NB_RD_PAGES = 5,     ///< special pages progress. key = book; a = unlocked, b = total
    NB_RD_VICTORIES = 6, ///< victory endings progress. key = book; a = found, b = total
};

/**
 * @brief A book's size in one int (a NekoReader record's `c`): story pages in the low
 *        16 bits, words in hundreds above them (both capped).
 * @param nodes Story pages (book_size()).
 * @param words Words of their text.
 */
#define NB_RD_SIZE(nodes, words) \
    ((int32_t)(((nodes) > 0xffff ? 0xffff : (nodes)) | ((words) / 100 > 0x7fff ? 0x7fff : (words) / 100) << 16))
#define NB_RD_NODES(size) ((int)((size) & 0xffff))              ///< story pages of an NB_RD_SIZE()
#define NB_RD_WORDS(size) ((int)(((size) >> 16) & 0x7fff) * 100) ///< words of an NB_RD_SIZE(), rounded down to hundreds
#define NB_RD_BOOK32(key) ((int32_t)(uint32_t)(key)) ///< NB_RD_ENDING's b: the book's key, low 32 bits

/*
 * What each app has left to do, for NekoBit's mission offers. Each app writes its
 * file on exit, only when it changed (never while playing). minui only reads them to
 * choose offers: rewards still come from the signed journal and the paid ledger, so
 * editing these gains nothing.
 *
 * NB_SD_READER_BOOKS, one line per gamebook NekoReader has seen in its library:
 *   "<key %016llx> <NB_RD_SIZE> <victory endings> <found> <mtime> <bytes>\t<path>\t<title>\n"
 *   (found: victory endings its save has reached; mtime, bytes and path are
 *   NekoReader's cache, so an unchanged book isn't opened again).
 * NB_SD_CHESS_LEFT: "puzzles_left=<n>\nbest_win=<level, -1 = none>\n" (games vs MiaUI).
 */
#define NB_SD_READER_BOOKS NB_SD_DIR "/nekoreader.txt"
#define NB_SD_CHESS_LEFT   NB_SD_DIR "/nekochess.txt"

/** NekoChess kinds. Levels: 0 Beginner, 1 Amateur, 2 Tactician, 3 Club, 4 Master. Two-player games are never reported. */
enum {
    NB_CH_PUZZLE = 1,  ///< an Academy puzzle solved. key = position hash; a = NB_CH_SEC_*; b = 1 if hinted
    NB_CH_SECTION = 2, ///< Academy section progress. key = section id; a = solved, b = total
    NB_CH_FIRST = 3,   ///< a first, once ever. key = NB_CH_FIRST_*
    // a game vs the AI: a = level, b = the player's moves, c = NB_CH_* flags
    NB_CH_WIN = 4,
    NB_CH_DRAW = 5,    ///< agreed, stalemate, repetition, 50 moves, material
    NB_CH_LOSS = 6,
};
enum { // NB_CH_PUZZLE's a: what kind of puzzle, for its reward
    NB_CH_SEC_MATE1, NB_CH_SEC_MATE2, NB_CH_SEC_MATE3, NB_CH_SEC_MATE4,
    NB_CH_SEC_PATTERN, NB_CH_SEC_TACTIC, NB_CH_SEC_OPENING, NB_CH_SEC_COUNT
};
enum { // NB_CH_FIRST's key
    NB_CH_FIRST_CASTLE, NB_CH_FIRST_PROMOTION, NB_CH_FIRST_EN_PASSANT, NB_CH_FIRST_CHECKMATE, NB_CH_FIRST_COUNT
};
#define NB_CH_LEVELS   5
#define NB_CH_ASSISTED 1 // hints or undo were used
#define NB_CH_HARDCORE 2 // no hints, no undo, no legal-move help
#define NB_CH_RESIGNED 4 // the player resigned (a loss)
// NekoChess's own budget (3 per 30 minutes of play, in its signed stats) lets
// this game pay its repeatable reward: a repeat win, a draw, a lost game
// played to the end. First wins and other one-time rewards don't need it.
#define NB_CH_REPEAT   8
#define NB_CH_DRAW_MIN_MOVES 10 // fewer pays nothing: NekoChess accepts a draw on move 1
#define NB_CH_GAME_MIN_MOVES 15 // a lost game counts as played to the end from here

/**
 * One fact, 128 bytes, appended with one write() (whole on tmpfs).
 * `label` is display text for NekoBit's banner, in the player's language:
 * the book's title, "Mate in 2", "Tactician"...
 */
typedef struct NB_AppEvent {
    uint32_t magic;   ///< NB_EVENT_MAGIC
    uint8_t version;  ///< NB_EVENT_VERSION
    uint8_t app;      ///< NB_APP_*
    uint16_t kind;    ///< NB_RD_* / NB_CH_*
    uint64_t key;     ///< content identity (NB_keyStr) or a kind's small id
    uint64_t mono_ms; ///< CLOCK_MONOTONIC when reported: also makes every record unique
    int32_t a, b, c;  ///< kind-specific values (see the kinds)
    char label[NB_EVENT_LABEL];
    uint32_t check;   ///< NB_eventCheck() of everything before it
} NB_AppEvent;

typedef char NB_AppEvent_is_128_bytes[sizeof(NB_AppEvent) == 128 ? 1 : -1];

#define NB_KEY_SEED 0xcbf29ce484222325ull

/**
 * @brief Folds a string into a content key (FNV-1a 64), with a separator so
 *        "ab"+"c" and "a"+"bc" differ.
 * @param h   NB_KEY_SEED for a new key, or a key to extend
 * @param s   the text (NULL counts as "")
 * @return    the extended key
 *
 * A book is NB_keyStr(NB_keyStr(NB_keyStr(NB_KEY_SEED, title), author), language);
 * one of its endings is NB_keyStr(book, node name).
 */
static inline uint64_t NB_keyStr(uint64_t h, const char* s) {
    for (const uint8_t* p = (const uint8_t*)(s ? s : ""); *p; p++) h = (h ^ *p) * 0x100000001b3ull;
    return (h ^ 0x1f) * 0x100000001b3ull;
}

/**
 * @brief The record's signature: FNV-1a 32 over a salt and every byte before
 *        `check`, the same strength as minarch's achievement progress check.
 * @param e the record
 * @return  the value its `check` must hold
 */
static inline uint32_t NB_eventCheck(const NB_AppEvent* e) {
    static const char salt[] = "NekoBit journal 1";
    uint32_t sum = 2166136261u;
    for (size_t i = 0; i < sizeof(salt) - 1; i++) sum = (sum ^ (uint8_t)salt[i]) * 16777619u;
    const uint8_t* p = (const uint8_t*)e;
    for (size_t i = 0; i < offsetof(NB_AppEvent, check); i++) sum = (sum ^ p[i]) * 16777619u;
    return sum;
}

/**
 * @brief Tells NekoBit about a milestone: appends one signed record to the
 *        tmpfs journal. Never touches the SD card.
 * @param app   NB_APP_*
 * @param kind  the app's NB_RD_* / NB_CH_* kind
 * @param key   content key or the kind's id (see the kind)
 * @param a,b,c kind-specific values
 * @param label banner text, UTF-8 (cut at a character boundary), NULL = none
 * @return 0 when written, -1 when it couldn't be (or the journal is full)
 */
static inline int NB_report(int app, int kind, uint64_t key, int a, int b, int c, const char* label) {
    NB_AppEvent e;
    memset(&e, 0, sizeof(e));
    e.magic = NB_EVENT_MAGIC;
    e.version = NB_EVENT_VERSION;
    e.app = (uint8_t)app;
    e.kind = (uint16_t)kind;
    e.key = key;
    e.mono_ms = NB_monoMs();
    e.a = a;
    e.b = b;
    e.c = c;
    if (label) {
        size_t n = strlen(label);
        if (n >= sizeof(e.label)) {
            n = sizeof(e.label) - 1;
            while (n > 0 && ((uint8_t)label[n] & 0xc0) == 0x80) n--;
        }
        memcpy(e.label, label, n);
    }
    e.check = NB_eventCheck(&e);

    mkdir(NB_TMP_DIR, 0755);
    int fd = open(NB_TMP_EVENTS, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return -1;
    struct stat st;
    int ok = !fstat(fd, &st) && st.st_size < (off_t)(NB_EVENTS_MAX * sizeof(e)) &&
             write(fd, &e, sizeof(e)) == (ssize_t)sizeof(e);
    close(fd);
    return ok ? 0 : -1;
}

/*
 * NekoBit's toast: how a native MiaUI app may show that it told NekoBit something.
 * NB_TOAST_FACE fades in, stays and fades out, inside something the app already shows
 * (NekoChess: the title pill of its game panel, whose text gives way to the face).
 * NekoReader shows nothing: its event screen's trophy pill is the feedback.
 * Never a number: NekoBit's banner in minui says what it was worth.
 * The timing is shared here; each app draws it with its own UI code.
 */
#define NB_TOAST_FACE    "(^-^)"
#define NB_TOAST_IN_MS   400
#define NB_TOAST_HOLD_MS 1900
#define NB_TOAST_OUT_MS  400
#define NB_TOAST_MS      (NB_TOAST_IN_MS + NB_TOAST_HOLD_MS + NB_TOAST_OUT_MS)

/**
 * @brief How far the toast shows, a while after it started.
 * @param elapsed_ms Milliseconds since it started.
 * @return 0..1000: 1000 fully shown, 0 not at all (also once it's over). Eased: out-quad
 *         coming in, in-quad going out.
 */
static inline int NB_toastShown(uint32_t elapsed_ms) {
    if (elapsed_ms >= NB_TOAST_MS) return 0;
    if (elapsed_ms < NB_TOAST_IN_MS) {
        float u = 1.0f - (float)elapsed_ms / NB_TOAST_IN_MS;
        return (int)(1000.0f * (1.0f - u * u));
    }
    if (elapsed_ms < NB_TOAST_IN_MS + NB_TOAST_HOLD_MS) return 1000;
    float u = (float)(elapsed_ms - NB_TOAST_IN_MS - NB_TOAST_HOLD_MS) / NB_TOAST_OUT_MS;
    return (int)(1000.0f * (1.0f - u * u));
}

/**
 * @brief When a toast should count as started, for a new report.
 * @param start  When the current toast started (ignored when !active).
 * @param active A toast was started before.
 * @param now    Now, in the same milliseconds.
 * @return The start to keep: a toast still coming in goes on, one fully shown stays for a
 *         whole hold again (no second fade), one going out or over starts again.
 */
static inline uint32_t NB_toastRestart(uint32_t start, int active, uint32_t now) {
    uint32_t elapsed = now - start;
    if (!active || elapsed >= NB_TOAST_IN_MS + NB_TOAST_HOLD_MS) return now;
    return elapsed < NB_TOAST_IN_MS ? start : now - NB_TOAST_IN_MS;
}

#endif
