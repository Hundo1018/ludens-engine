/* Damaged .fbx files through the importer's C reader (third_party/fbx), built with the address and undefined-behaviour
   sanitizers by tests/test_fbx.py: fbx_fuzz <file> <cut every n bytes> <how many changed copies>. Every cut and every
   copy with 1 to 8 random bytes changed must be read or refused with a message; the sanitizers stop on anything else. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

uint8_t *ludens_fbx_read(const uint8_t *data, size_t size, size_t *out_size, char *message, size_t cap);
void ludens_fbx_free(uint8_t *out);

static long count_read, count_refused;

static void try(const uint8_t *data, size_t size) {
    size_t out_size = 0;
    char message[256] = {0};
    uint8_t *copy = malloc(size ? size : 1); /* its own block, so that one byte past the end is caught */
    if (size) memcpy(copy, data, size);
    uint8_t *out = ludens_fbx_read(copy, size, &out_size, message, sizeof message);
    if (out) {
        count_read++;
    } else {
        count_refused++;
        if (!message[0]) {
            fprintf(stderr, "refused without a message\n");
            exit(1);
        }
    }
    ludens_fbx_free(out);
    free(copy);
}

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 2;
    fseek(f, 0, SEEK_END);
    size_t n = (size_t)ftell(f);
    rewind(f);
    uint8_t *data = malloc(n), *work = malloc(n);
    if (fread(data, 1, n, f) != n) return 2;
    fclose(f);
    for (size_t k = 0; k < n; k += (size_t)atol(argv[2])) try(data, k);
    printf("cut %ld %ld\n", count_read, count_refused);
    count_read = count_refused = 0;
    srand48(153);
    for (long k = atol(argv[3]); k > 0; k--) {
        memcpy(work, data, n);
        for (long e = 1 + lrand48() % 8; e > 0; e--) work[(size_t)lrand48() % n] = (uint8_t)lrand48();
        try(work, n);
    }
    printf("changed %ld %ld\n", count_read, count_refused);
    free(data);
    free(work);
    return 0;
}
