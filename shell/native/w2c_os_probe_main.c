/* The os probe on Linux (scripts/w2c_host.py --os-probe): w2c_os_probe.c with files on disk under a directory and no
 * clipboard. usage: os_probe <phase 1|2> <files root>; prints `LUDENS_OS {...}`, exits 0 when the probe passed. */
#define W2C_NO_MAIN
#include "w2c_host.c"
#include "w2c_os_probe.c"

int main(int argc, char** argv) {
  if (argc != 3) {
    fprintf(stderr, "usage: os_probe <phase 1|2> <files root>\n");
    return 2;
  }
  g_files_root = argv[2];
  wasm_rt_init();
  if (!os_probe_start(atoi(argv[1]))) return 1;
  while (!os_probe_step()) {
  }
  printf("LUDENS_OS %s\n", os_probe_result());
  return os_ok ? 0 : 1;
}
