#define _POSIX_C_SOURCE 200809L
#include "cheats.h"

#include <ctype.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef RETRO_MEMORY_SYSTEM_RAM
#define RETRO_MEMORY_SYSTEM_RAM 2
#endif

typedef struct {
    char* filename; // basename, e.g. "Contra (USA) (Game Genie).cht"
    char* fullpath;
} CheatVariant;

static struct {
    char root_dir[512]; // <cheats_root>/<emu_tag>
    char rom_stem[256];
    char sel_path[780];
    CheatCoreFuncs funcs;

    CheatVariant* variants;
    int variant_count;
    int active_variant;
    int variant_dirty;

    CheatEntry* entries;
    int count;
    int cap;
    char* globals_raw; // non-cheatN_ header lines
    char* tail_raw;    // unparsed entries >= CHEATS_MAX_ENTRIES preserved verbatim

    int dirty;
    int session_suppressed;
    int active_ram_count;
    int tail_count;
} ch;

static char* xstrdup(const char* s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char* p = malloc(n + 1);
    if (p) memcpy(p, s, n + 1);
    return p;
}

static void append_str(char** dst, const char* line) {
    if (!line || !line[0]) return;
    size_t old_len = *dst ? strlen(*dst) : 0;
    size_t add_len = strlen(line);
    char* nb = realloc(*dst, old_len + add_len + 2);
    if (!nb) return;
    memcpy(nb + old_len, line, add_len);
    nb[old_len + add_len] = '\n';
    nb[old_len + add_len + 1] = '\0';
    *dst = nb;
}

static void free_entries(void) {
    for (int i = 0; i < ch.count; i++) {
        free(ch.entries[i].desc);
        free(ch.entries[i].code);
        free(ch.entries[i].extra_lines);
    }
    free(ch.entries);
    ch.entries = NULL;
    ch.count = 0;
    ch.cap = 0;
    free(ch.globals_raw);
    ch.globals_raw = NULL;
    free(ch.tail_raw);
    ch.tail_raw = NULL;
    ch.tail_count = 0;
    ch.dirty = 0;
    ch.active_ram_count = 0;
}

static void recompute_ram_count(void) {
    int n = 0;
    for (int i = 0; i < ch.count; i++) {
        if (ch.entries[i].enable && ch.entries[i].handler == 1) n++;
    }
    ch.active_ram_count = n;
}

static int ensure_entry(int idx) {
    if (idx < 0 || idx >= CHEATS_MAX_ENTRIES) return -1;
    if (idx >= ch.cap) {
        int ncap = ch.cap == 0 ? 32 : ch.cap;
        while (ncap <= idx) ncap *= 2;
        if (ncap > CHEATS_MAX_ENTRIES) ncap = CHEATS_MAX_ENTRIES;
        CheatEntry* ne = realloc(ch.entries, (size_t)ncap * sizeof(CheatEntry));
        if (!ne) return -1;
        memset(ne + ch.cap, 0, (size_t)(ncap - ch.cap) * sizeof(CheatEntry));
        ch.entries = ne;
        ch.cap = ncap;
    }
    while (ch.count <= idx) {
        ch.entries[ch.count].cheat_type = 1;
        ch.entries[ch.count].memory_search_size = 3;
        ch.entries[ch.count].repeat_count = 1;
        ch.count++;
    }
    return 0;
}

static char* unquote_val(char* v) {
    while (*v == ' ' || *v == '\t') v++;
    size_t len = strlen(v);
    while (len > 0 && (v[len - 1] == ' ' || v[len - 1] == '\t' || v[len - 1] == '\r' || v[len - 1] == '\n')) {
        v[--len] = '\0';
    }
    if (len >= 2 && v[0] == '"' && v[len - 1] == '"') {
        v[len - 1] = '\0';
        v++;
        // Unescape \" and \\ in place
        char* r = v;
        char* w = v;
        while (*r) {
            if (r[0] == '\\' && (r[1] == '"' || r[1] == '\\')) {
                *w++ = r[1];
                r += 2;
            } else {
                *w++ = *r++;
            }
        }
        *w = '\0';
    }
    return v;
}

static void write_quoted(FILE* f, const char* s) {
    fputc('"', f);
    if (s) {
        for (const char* p = s; *p; p++) {
            if (*p == '"' || *p == '\\') fputc('\\', f);
            fputc(*p, f);
        }
    }
    fputc('"', f);
}

static int parse_cht_file(const char* path) {
    free_entries();
    FILE* f = fopen(path, "rb");
    if (!f) return -1;

    char* line = NULL;
    size_t lcap = 0;
    ssize_t llen;
    while ((llen = getline(&line, &lcap, f)) >= 0) {
        while (llen > 0 && (line[llen - 1] == '\n' || line[llen - 1] == '\r')) {
            line[--llen] = '\0';
        }
        char* p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\0' || *p == '#') continue;

        char* raw_copy = xstrdup(p);
        char* eq = strchr(p, '=');
        if (!eq) { free(raw_copy); continue; }
        *eq = '\0';
        char* key = p;
        char* k_end = eq - 1;
        while (k_end >= key && (*k_end == ' ' || *k_end == '\t')) *k_end-- = '\0';
        char* raw_val = eq + 1;

        if (strcmp(key, "cheats") == 0) { free(raw_copy); continue; }

        if (strncmp(key, "cheat", 5) == 0 && isdigit((unsigned char)key[5])) {
            char* endptr = NULL;
            long idx = strtol(key + 5, &endptr, 10);
            if (endptr && *endptr == '_' && idx >= 0) {
                if (idx >= CHEATS_MAX_ENTRIES) {
                    append_str(&ch.tail_raw, raw_copy);
                    if (strcmp(endptr + 1, "desc") == 0) ch.tail_count++;
                    free(raw_copy);
                    continue;
                }
                if (ensure_entry((int)idx) != 0) { free(raw_copy); continue; }
                CheatEntry* e = &ch.entries[idx];
                const char* field = endptr + 1;
                char* val = unquote_val(raw_val);
                if (strcmp(field, "desc") == 0) {
                    free(e->desc);
                    e->desc = xstrdup(val);
                } else if (strcmp(field, "code") == 0) {
                    free(e->code);
                    e->code = xstrdup(val);
                } else if (strcmp(field, "enable") == 0) {
                    e->enable = (strcmp(val, "true") == 0 || strcmp(val, "1") == 0);
                } else if (strcmp(field, "handler") == 0) {
                    e->handler = (int)strtol(val, NULL, 0);
                } else if (strcmp(field, "address") == 0) {
                    e->address = (uint32_t)strtoul(val, NULL, 0);
                } else if (strcmp(field, "address_bit_position") == 0) {
                    e->address_bit_position = (int)strtol(val, NULL, 0);
                } else if (strcmp(field, "value") == 0) {
                    e->value = (uint32_t)strtoul(val, NULL, 0);
                } else if (strcmp(field, "cheat_type") == 0) {
                    e->cheat_type = (int)strtol(val, NULL, 0);
                } else if (strcmp(field, "memory_search_size") == 0) {
                    e->memory_search_size = (int)strtol(val, NULL, 0);
                } else if (strcmp(field, "big_endian") == 0) {
                    e->big_endian = (strcmp(val, "true") == 0 || strcmp(val, "1") == 0);
                } else if (strcmp(field, "repeat_count") == 0) {
                    e->repeat_count = (int)strtol(val, NULL, 0);
                    if (e->repeat_count < 1) e->repeat_count = 1;
                } else if (strcmp(field, "repeat_add_to_value") == 0) {
                    e->repeat_add_to_value = (int)strtol(val, NULL, 0);
                } else if (strcmp(field, "repeat_add_to_address") == 0) {
                    e->repeat_add_to_address = (int)strtol(val, NULL, 0);
                } else {
                    append_str(&e->extra_lines, raw_copy);
                }
                free(raw_copy);
                continue;
            }
        }
        append_str(&ch.globals_raw, raw_copy);
        free(raw_copy);
    }
    free(line);
    fclose(f);
    recompute_ram_count();
    return 0;
}

static int variant_cmp(const void* a, const void* b) {
    const CheatVariant* va = a;
    const CheatVariant* vb = b;
    char exact[300];
    snprintf(exact, sizeof(exact), "%s.cht", ch.rom_stem);
    int ea = (strcmp(va->filename, exact) == 0);
    int eb = (strcmp(vb->filename, exact) == 0);
    if (ea != eb) return eb - ea;
    return strcmp(va->filename, vb->filename);
}

static void scan_variants(void) {
    DIR* d = opendir(ch.root_dir);
    if (!d) return;
    size_t stem_len = strlen(ch.rom_stem);
    struct dirent* de;
    while ((de = readdir(d)) != NULL) {
        const char* n = de->d_name;
        size_t nl = strlen(n);
        if (nl < 5 || strcmp(n + nl - 4, ".cht") != 0) continue;
        int match = 0;
        if (nl == stem_len + 4 && strncmp(n, ch.rom_stem, stem_len) == 0) match = 1;
        else if (nl > stem_len + 6 && strncmp(n, ch.rom_stem, stem_len) == 0 && strncmp(n + stem_len, " (", 2) == 0) match = 1;
        if (!match) continue;

        CheatVariant* nv = realloc(ch.variants, (size_t)(ch.variant_count + 1) * sizeof(CheatVariant));
        if (!nv) break;
        ch.variants = nv;
        ch.variants[ch.variant_count].filename = xstrdup(n);
        char full[768];
        snprintf(full, sizeof(full), "%s/%s", ch.root_dir, n);
        ch.variants[ch.variant_count].fullpath = xstrdup(full);
        ch.variant_count++;
    }
    closedir(d);
    if (ch.variant_count > 1) {
        qsort(ch.variants, (size_t)ch.variant_count, sizeof(CheatVariant), variant_cmp);
    }
}

void Cheats_init(const char* cheats_root, const char* emu_tag, const char* rom_stem, CheatCoreFuncs funcs, int ra_active) {
    Cheats_quit();
    if (!cheats_root || !emu_tag || !rom_stem || !rom_stem[0]) return;

    snprintf(ch.root_dir, sizeof(ch.root_dir), "%s/%s", cheats_root, emu_tag);
    snprintf(ch.rom_stem, sizeof(ch.rom_stem), "%s", rom_stem);
    snprintf(ch.sel_path, sizeof(ch.sel_path), "%s/%s.cht.sel", ch.root_dir, ch.rom_stem);
    ch.funcs = funcs;
    ch.session_suppressed = ra_active ? 1 : 0;

    scan_variants();
    if (ch.variant_count == 0) return;

    int chosen = -1;
    FILE* sf = fopen(ch.sel_path, "rb");
    if (sf) {
        char sel[300] = {0};
        if (fgets(sel, sizeof(sel), sf)) {
            size_t sl = strlen(sel);
            while (sl > 0 && (sel[sl - 1] == '\n' || sel[sl - 1] == '\r')) sel[--sl] = '\0';
            for (int i = 0; i < ch.variant_count; i++) {
                if (strcmp(ch.variants[i].filename, sel) == 0) {
                    chosen = i;
                    break;
                }
            }
        }
        fclose(sf);
    }
    if (chosen < 0) chosen = 0;

    ch.active_variant = chosen;
    parse_cht_file(ch.variants[chosen].fullpath);
    if (!ch.session_suppressed) {
        Cheats_applyCore();
    }
}

void Cheats_quit(void) {
    free_entries();
    for (int i = 0; i < ch.variant_count; i++) {
        free(ch.variants[i].filename);
        free(ch.variants[i].fullpath);
    }
    free(ch.variants);
    memset(&ch, 0, sizeof(ch));
}

int Cheats_variantCount(void) { return ch.variant_count; }
const char* Cheats_variantName(int index) {
    return (index >= 0 && index < ch.variant_count) ? ch.variants[index].filename : NULL;
}
int Cheats_activeVariant(void) { return ch.active_variant; }

int Cheats_selectVariant(int index) {
    if (index < 0 || index >= ch.variant_count || index == ch.active_variant) return 0;
    Cheats_saveIfDirty();
    if (ch.funcs.reset) ch.funcs.reset();
    ch.active_variant = index;
    ch.variant_dirty = 1;
    parse_cht_file(ch.variants[index].fullpath);
    if (!ch.session_suppressed) Cheats_applyCore();
    return 1;
}

int Cheats_count(void) { return ch.count; }
const CheatEntry* Cheats_get(int index) {
    return (index >= 0 && index < ch.count) ? &ch.entries[index] : NULL;
}

int Cheats_isSuppressed(void) { return ch.session_suppressed; }

void Cheats_unsuppress(void) {
    if (!ch.session_suppressed) return;
    ch.session_suppressed = 0;
    recompute_ram_count();
    Cheats_applyCore();
}

void Cheats_setEnabled(int index, int enable) {
    if (index < 0 || index >= ch.count) return;
    int val = enable ? 1 : 0;
    if (ch.entries[index].enable != val) {
        ch.entries[index].enable = val;
        ch.dirty = 1;
        recompute_ram_count();
        if (!ch.session_suppressed && ch.entries[index].handler == 0) {
            Cheats_applyCore();
        }
    }
}

void Cheats_disableAll(void) {
    for (int i = 0; i < ch.count; i++) {
        if (ch.entries[i].enable) {
            ch.entries[i].enable = 0;
            ch.dirty = 1;
        }
    }
    ch.active_ram_count = 0;
    if (!ch.session_suppressed && ch.funcs.reset) {
        ch.funcs.reset();
    }
}

void Cheats_applyCore(void) {
    if (ch.session_suppressed) return;
    if (ch.funcs.reset) ch.funcs.reset();
    if (!ch.funcs.set) return;
    unsigned core_idx = 0;
    for (int i = 0; i < ch.count; i++) {
        CheatEntry* e = &ch.entries[i];
        if (e->enable && e->handler == 0 && e->code && e->code[0]) {
            ch.funcs.set(core_idx++, true, e->code);
        }
    }
}

int Cheats_hasActiveRam(void) {
    return !ch.session_suppressed && ch.active_ram_count > 0;
}

static uint32_t read_ram_val(const uint8_t* ram, size_t ram_size, uint32_t addr, int msize, int bit_pos, int big_endian, int* ok) {
    *ok = 0;
    uint32_t bytes = (msize == 4) ? 2 : (msize == 5) ? 4 : 1;
    if ((uint64_t)addr + bytes > ram_size) return 0;
    *ok = 1;
    if (msize <= 2) {
        uint8_t mask = (msize == 0) ? 0x01 : (msize == 1) ? 0x03 : 0x0F;
        return (ram[addr] >> (bit_pos & 7)) & mask;
    }
    if (bytes == 1) return ram[addr];
    if (bytes == 2) {
        return big_endian
            ? (((uint32_t)ram[addr] << 8) | ram[addr + 1])
            : (((uint32_t)ram[addr + 1] << 8) | ram[addr]);
    }
    return big_endian
        ? (((uint32_t)ram[addr] << 24) | ((uint32_t)ram[addr + 1] << 16) | ((uint32_t)ram[addr + 2] << 8) | ram[addr + 3])
        : (((uint32_t)ram[addr + 3] << 24) | ((uint32_t)ram[addr + 2] << 16) | ((uint32_t)ram[addr + 1] << 8) | ram[addr]);
}

static void write_ram_val(uint8_t* ram, size_t ram_size, uint32_t addr, int msize, int bit_pos, int big_endian, uint32_t val) {
    uint32_t bytes = (msize == 4) ? 2 : (msize == 5) ? 4 : 1;
    if ((uint64_t)addr + bytes > ram_size) return;
    if (msize <= 2) {
        uint8_t mask = (msize == 0) ? 0x01 : (msize == 1) ? 0x03 : 0x0F;
        uint8_t shift = (uint8_t)(bit_pos & 7);
        ram[addr] = (uint8_t)((ram[addr] & ~(mask << shift)) | ((val & mask) << shift));
        return;
    }
    if (bytes == 1) {
        ram[addr] = (uint8_t)(val & 0xFF);
    } else if (bytes == 2) {
        if (big_endian) {
            ram[addr] = (uint8_t)((val >> 8) & 0xFF);
            ram[addr + 1] = (uint8_t)(val & 0xFF);
        } else {
            ram[addr] = (uint8_t)(val & 0xFF);
            ram[addr + 1] = (uint8_t)((val >> 8) & 0xFF);
        }
    } else {
        if (big_endian) {
            ram[addr] = (uint8_t)((val >> 24) & 0xFF);
            ram[addr + 1] = (uint8_t)((val >> 16) & 0xFF);
            ram[addr + 2] = (uint8_t)((val >> 8) & 0xFF);
            ram[addr + 3] = (uint8_t)(val & 0xFF);
        } else {
            ram[addr] = (uint8_t)(val & 0xFF);
            ram[addr + 1] = (uint8_t)((val >> 8) & 0xFF);
            ram[addr + 2] = (uint8_t)((val >> 16) & 0xFF);
            ram[addr + 3] = (uint8_t)((val >> 24) & 0xFF);
        }
    }
}

static uint32_t max_for_size(int msize) {
    switch (msize) {
    case 0: return 1u;
    case 1: return 3u;
    case 2: return 15u;
    case 3: return 0xFFu;
    case 4: return 0xFFFFu;
    default: return 0xFFFFFFFFu;
    }
}

void Cheats_applyFrame(void) {
    if (!Cheats_hasActiveRam()) return;
    if (!ch.funcs.get_mem_data || !ch.funcs.get_mem_size) return;

    uint8_t* ram = (uint8_t*)ch.funcs.get_mem_data(RETRO_MEMORY_SYSTEM_RAM);
    size_t ram_size = ch.funcs.get_mem_size(RETRO_MEMORY_SYSTEM_RAM);
    if (!ram || ram_size == 0) return;

    int skip_next = 0;
    int was_conditional = 0;
    int disabled_any = 0;

    for (int i = 0; i < ch.count; i++) {
        CheatEntry* e = &ch.entries[i];
        if (!e->enable || e->handler != 1) {
            skip_next = 0;
            was_conditional = 0;
            continue;
        }
        if (skip_next) {
            skip_next = 0;
            was_conditional = 0;
            continue;
        }

        if (e->cheat_type >= 4 && e->cheat_type <= 7) {
            int ok = 0;
            uint32_t cur = read_ram_val(ram, ram_size, e->address, e->memory_search_size, e->address_bit_position, e->big_endian, &ok);
            int pass = 0;
            if (ok) {
                if (e->cheat_type == 4) pass = (cur == e->value);
                else if (e->cheat_type == 5) pass = (cur != e->value);
                else if (e->cheat_type == 6) pass = (cur < e->value);
                else if (e->cheat_type == 7) pass = (cur > e->value);
            }
            skip_next = !pass;
            was_conditional = 1;
            continue;
        }

        int reps = e->repeat_count > 0 ? e->repeat_count : 1;
        uint32_t maxv = max_for_size(e->memory_search_size);
        for (int r = 0; r < reps; r++) {
            uint64_t addr64 = (uint64_t)e->address + (uint64_t)((int64_t)r * e->repeat_add_to_address);
            if (addr64 >= ram_size) break;
            uint32_t addr = (uint32_t)addr64;
            uint32_t v = (uint32_t)((int64_t)e->value + (int64_t)r * (int64_t)e->repeat_add_to_value);

            if (e->cheat_type == 1) {
                write_ram_val(ram, ram_size, addr, e->memory_search_size, e->address_bit_position, e->big_endian, v);
            } else if (e->cheat_type == 2 || e->cheat_type == 3) {
                int ok = 0;
                uint32_t cur = read_ram_val(ram, ram_size, addr, e->memory_search_size, e->address_bit_position, e->big_endian, &ok);
                if (ok) {
                    uint64_t next = cur;
                    if (e->cheat_type == 2) {
                        next = (uint64_t)cur + v;
                        if (next > maxv) next = maxv;
                    } else {
                        next = (cur > v) ? (uint64_t)(cur - v) : 0;
                    }
                    write_ram_val(ram, ram_size, addr, e->memory_search_size, e->address_bit_position, e->big_endian, (uint32_t)next);
                }
            }
        }

        // Standalone Increase/Decrease executes once and auto-untoggles
        if (!was_conditional && (e->cheat_type == 2 || e->cheat_type == 3)) {
            e->enable = 0;
            ch.dirty = 1;
            disabled_any = 1;
        }
        was_conditional = 0;
    }

    if (disabled_any) recompute_ram_count();
}

int Cheats_saveIfDirty(void) {
    if (ch.variant_dirty && ch.variant_count > 0) {
        char tmp[790];
        snprintf(tmp, sizeof(tmp), "%s.tmp", ch.sel_path);
        FILE* sf = fopen(tmp, "wb");
        if (sf) {
            fprintf(sf, "%s\n", ch.variants[ch.active_variant].filename);
            fflush(sf);
            fsync(fileno(sf));
            fclose(sf);
            rename(tmp, ch.sel_path);
        }
        ch.variant_dirty = 0;
    }

    if (!ch.dirty || ch.variant_count == 0) return 0;

    const char* dst = ch.variants[ch.active_variant].fullpath;
    char tmp[780];
    snprintf(tmp, sizeof(tmp), "%s.tmp", dst);
    FILE* f = fopen(tmp, "wb");
    if (!f) return -1;

    int total_count = ch.count + ch.tail_count;
    fprintf(f, "cheats = %d\n", total_count);
    if (ch.globals_raw) fputs(ch.globals_raw, f);

    for (int i = 0; i < ch.count; i++) {
        CheatEntry* e = &ch.entries[i];
        fprintf(f, "\ncheat%d_desc = ", i);
        write_quoted(f, e->desc ? e->desc : "");
        fputc('\n', f);
        if (e->code) {
            fprintf(f, "cheat%d_code = ", i);
            write_quoted(f, e->code);
            fputc('\n', f);
        }
        fprintf(f, "cheat%d_enable = %s\n", i, e->enable ? "true" : "false");
        if (e->handler != 0 || !e->code) {
            fprintf(f, "cheat%d_handler = %d\n", i, e->handler);
        }
        if (e->handler == 1 || e->address != 0 || e->value != 0) {
            fprintf(f, "cheat%d_address = %u\n", i, e->address);
            fprintf(f, "cheat%d_address_bit_position = %d\n", i, e->address_bit_position);
            fprintf(f, "cheat%d_value = %u\n", i, e->value);
            fprintf(f, "cheat%d_cheat_type = %d\n", i, e->cheat_type);
            fprintf(f, "cheat%d_memory_search_size = %d\n", i, e->memory_search_size);
            fprintf(f, "cheat%d_big_endian = %s\n", i, e->big_endian ? "true" : "false");
            if (e->repeat_count > 1 || e->repeat_add_to_value != 0 || e->repeat_add_to_address != 0) {
                fprintf(f, "cheat%d_repeat_count = %d\n", i, e->repeat_count);
                fprintf(f, "cheat%d_repeat_add_to_value = %d\n", i, e->repeat_add_to_value);
                fprintf(f, "cheat%d_repeat_add_to_address = %d\n", i, e->repeat_add_to_address);
            }
        }
        if (e->extra_lines) fputs(e->extra_lines, f);
    }
    if (ch.tail_raw) {
        fputc('\n', f);
        fputs(ch.tail_raw, f);
    }

    fflush(f);
    fsync(fileno(f));
    fclose(f);
    if (rename(tmp, dst) != 0) {
        unlink(tmp);
        return -1;
    }
    ch.dirty = 0;
    return 1;
}
