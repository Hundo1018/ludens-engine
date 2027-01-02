/* What of ufbx is compiled: reading FBX, triangles, index buffers and sampled animation; no files (the importer has the
   bytes), no .obj, and no SSE, so the native build does the arithmetic the wasm64 build does. UFBX_UBSAN: shifts by 64 or
   more are masked in the C instead of left to the x86 instruction. */
#define UFBX_MINIMAL
#define UFBX_ENABLE_TRIANGULATION
#define UFBX_ENABLE_INDEX_GENERATION
#define UFBX_ENABLE_ANIMATION_BAKING
#define UFBX_NO_STDIO
#define UFBX_NO_SSE
#define UFBX_EXTERNAL_MATH
#define UFBX_UBSAN 1
/* The wasm runtime has no memchr (fbx_libc.c). <string.h> comes first: glibc 2.43 defines memchr as a macro there, which would
   replace this one if the header were included later. */
#include <string.h>
#undef memchr
#define memchr ludens_fbx_memchr
const void *ludens_fbx_memchr(const void *ptr, int value, size_t count);
