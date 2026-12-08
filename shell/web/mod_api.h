/* The mod API, version 1 (docs/mods.md, issue #148): the only functions a mod can import. Build a mod with
   `python3 scripts/build_mod.py mod.c --name NAME --version X.Y.Z --out DIR`. */
#ifndef LUDENS_MOD_API_H
#define LUDENS_MOD_API_H
#define LUDENS_IMPORT(n) __attribute__((import_module("ludens"), import_name(#n)))
#define LUDENS_EXPORT(n) __attribute__((export_name(#n)))

LUDENS_IMPORT(log) void ludens_log(const char *text, int len);
LUDENS_IMPORT(get_var) long long ludens_get_var(int key);
LUDENS_IMPORT(set_var) void ludens_set_var(int key, long long value);
LUDENS_IMPORT(command) int ludens_command(const char *line, int len); /* 0 queued, -1 refused */
LUDENS_IMPORT(event_count) int ludens_event_count(void);
LUDENS_IMPORT(event_kind) int ludens_event_kind(int i);
LUDENS_IMPORT(event_value) long long ludens_event_value(int i, int j);

#endif
