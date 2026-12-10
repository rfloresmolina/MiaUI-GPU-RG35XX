#ifndef __CHEATS_H__
#define __CHEATS_H__

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CHEATS_MAX_ENTRIES 4096

typedef struct {
    char* desc;
    char* code;
    char* extra_lines; // preserved unknown cheatN_* lines verbatim
    int enable;
    int handler;       // 0 = core (retro_cheat_set), 1 = frontend RAM patcher
    uint32_t address;
    int address_bit_position;
    uint32_t value;
    int cheat_type;    // 1=set, 2=inc, 3=dec, 4=if_eq, 5=if_neq, 6=if_lt, 7=if_gt
    int memory_search_size; // 0=1b, 1=2b, 2=4b, 3=8b, 4=16b, 5=32b
    int big_endian;
    int repeat_count;
    int repeat_add_to_value;
    int repeat_add_to_address;
} CheatEntry;

typedef struct {
    void (*reset)(void);
    void (*set)(unsigned index, bool enabled, const char* code);
    void* (*get_mem_data)(unsigned id);
    size_t (*get_mem_size)(unsigned id);
} CheatCoreFuncs;

void Cheats_init(const char* cheats_root, const char* emu_tag, const char* rom_stem, CheatCoreFuncs funcs, int ra_active);
void Cheats_quit(void);

int Cheats_variantCount(void);
const char* Cheats_variantName(int index);
int Cheats_activeVariant(void);
int Cheats_selectVariant(int index);

int Cheats_count(void);
const CheatEntry* Cheats_get(int index);

int Cheats_isSuppressed(void);
void Cheats_unsuppress(void);

void Cheats_setEnabled(int index, int enable);
void Cheats_disableAll(void);

void Cheats_applyCore(void);
int Cheats_hasActiveRam(void);
void Cheats_applyFrame(void);

int Cheats_saveIfDirty(void);

#endif
