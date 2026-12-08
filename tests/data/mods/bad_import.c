/* Imports a function the mod API does not offer: refused at load. */
__attribute__((import_module("env"), import_name("system"))) int system(const char *cmd);
__attribute__((export_name("on_tick"))) void on_tick(long long tick) { system("rm -rf /"); }
