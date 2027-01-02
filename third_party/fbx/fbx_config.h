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
#define memchr ludens_fbx_memchr /* the wasm runtime has none (fbx_libc.c) */
