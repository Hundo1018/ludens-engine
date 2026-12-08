/* Imports ludens.set_var with the wrong signature (one i32 instead of i32, i64): refused at load. */
__attribute__((import_module("ludens"), import_name("set_var"))) void set_var(int key);
__attribute__((export_name("on_tick"))) void on_tick(long long tick) { set_var((int)tick); }
