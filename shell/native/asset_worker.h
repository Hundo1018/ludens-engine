/* Packed files read on background threads (ludens-engine #154): the native side of os_asset_request (shell/web/os_host.mjs
 * has the web side). One translation unit includes this file (w2c_host.c, or asset_worker_test.c, which has no module).
 *
 * The thread that runs the module calls every function here; the workers only read files. A request is found in the pack's
 * list, queued and answered later: the answer waits in `done` until the module's thread takes it between frames. Nothing
 * blocks on the disk but the workers. */
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { ASSET_MAX = (4 << 20) - 16, /* bytes of one file: MAX_ASSET_BYTES, game/asset_files.mojo */
       ASSET_WORKERS = 2, ASSET_OK = 0, ASSET_NOT_FOUND = 1, ASSET_ERROR = 2 };

/* Read the whole pack file `file`, `n` bytes, into `dst`. Runs on a worker. ASSET_OK, or why not. */
typedef int (*AssetRead)(void* ctx, const char* file, uint8_t* dst, uint64_t n);

typedef struct {
  char* name; /* <asset name>.<kind>, what the game asks for */
  char* file; /* the file in the pack's directory */
  uint64_t bytes;
} AssetEntry;

typedef struct AssetJob {
  struct AssetJob* next;
  uint32_t id;
  const AssetEntry* entry;
  uint8_t* bytes; /* `head` free bytes, then the file */
  uint64_t head, n;
  int status;
} AssetJob;

typedef struct {
  AssetEntry* list;
  int n, cap, sorted;
  AssetRead read;
  void* ctx;
  uint64_t head;
  pthread_t threads[ASSET_WORKERS];
  int running;
  pthread_mutex_t lock;
  pthread_cond_t wake;
  AssetJob *todo, *todo_end, *done, *done_end; /* under `lock`, as is `stop` */
  int stop;
} AssetWorker;

static int asset_cmp(const void* a, const void* b) {
  return strcmp(((const AssetEntry*)a)->name, ((const AssetEntry*)b)->name);
}

/* Add a file of the pack. Only before the first request: the workers read the list without the lock. */
static void asset_add(AssetWorker* w, const char* name, const char* file, uint64_t bytes) {
  if (w->running) return;
  if (w->n == w->cap) {
    w->cap = w->cap ? 2 * w->cap : 64;
    w->list = realloc(w->list, (size_t)w->cap * sizeof *w->list);
  }
  w->list[w->n++] = (AssetEntry){strdup(name), strdup(file), bytes};
  w->sorted = 0;
}

static void asset_push(AssetJob** first, AssetJob** last, AssetJob* j) {
  j->next = NULL;
  if (*last) (*last)->next = j;
  else *first = j;
  *last = j;
}

static AssetJob* asset_pop(AssetJob** first, AssetJob** last) {
  AssetJob* j = *first;
  if (j && !(*first = j->next)) *last = NULL;
  return j;
}

static void* asset_thread(void* arg) {
  AssetWorker* w = arg;
  pthread_mutex_lock(&w->lock);
  for (;;) {
    while (!w->stop && !w->todo) pthread_cond_wait(&w->wake, &w->lock);
    if (w->stop) break;
    AssetJob* j = asset_pop(&w->todo, &w->todo_end);
    pthread_mutex_unlock(&w->lock);
    j->bytes = j->entry->bytes > ASSET_MAX ? NULL : malloc((size_t)(j->head + j->entry->bytes + 1));
    j->status = j->bytes ? w->read(w->ctx, j->entry->file, j->bytes + j->head, j->entry->bytes) : ASSET_ERROR;
    j->n = j->status == ASSET_OK ? j->entry->bytes : 0;
    pthread_mutex_lock(&w->lock);
    asset_push(&w->done, &w->done_end, j);
  }
  pthread_mutex_unlock(&w->lock);
  return NULL;
}

/* Ask for `name`; `head` bytes are left free before the file's. 0 = queued, -1 = the pack has no such file, or no thread. */
static int asset_request(AssetWorker* w, uint32_t id, const char* name, uint64_t head) {
  if (!w->read || w->n == 0) return -1;
  if (!w->sorted) qsort(w->list, (size_t)w->n, sizeof *w->list, asset_cmp), w->sorted = 1;
  AssetEntry key = {(char*)name, NULL, 0};
  const AssetEntry* e = bsearch(&key, w->list, (size_t)w->n, sizeof *w->list, asset_cmp);
  if (!e) return -1;
  if (!w->running) {
    pthread_mutex_init(&w->lock, NULL);
    pthread_cond_init(&w->wake, NULL);
    w->stop = 0;
    while (w->running < ASSET_WORKERS && pthread_create(&w->threads[w->running], NULL, asset_thread, w) == 0) w->running++;
    if (!w->running) return -1;
  }
  AssetJob* j = calloc(1, sizeof *j);
  j->id = id, j->entry = e, j->head = head;
  pthread_mutex_lock(&w->lock);
  asset_push(&w->todo, &w->todo_end, j);
  pthread_cond_signal(&w->wake);
  pthread_mutex_unlock(&w->lock);
  return 0;
}

/* The next answer, or NULL. The caller frees it, and its `bytes` or keeps them. */
static AssetJob* asset_take(AssetWorker* w) {
  if (!w->running) return NULL;
  pthread_mutex_lock(&w->lock);
  AssetJob* j = asset_pop(&w->done, &w->done_end);
  pthread_mutex_unlock(&w->lock);
  return j;
}

/* End the threads (each finishes the file it reads) and forget the pack. asset_add starts a new one. */
static void asset_stop(AssetWorker* w) {
  if (w->running) {
    pthread_mutex_lock(&w->lock);
    w->stop = 1;
    pthread_cond_broadcast(&w->wake);
    pthread_mutex_unlock(&w->lock);
    while (w->running) pthread_join(w->threads[--w->running], NULL);
    pthread_mutex_destroy(&w->lock);
    pthread_cond_destroy(&w->wake);
  }
  for (AssetJob* j; (j = asset_pop(&w->todo, &w->todo_end));) free(j);
  for (AssetJob* j; (j = asset_pop(&w->done, &w->done_end));) free(j->bytes), free(j);
  for (int i = 0; i < w->n; i++) free(w->list[i].name), free(w->list[i].file);
  free(w->list);
  memset(w, 0, sizeof *w);
}
