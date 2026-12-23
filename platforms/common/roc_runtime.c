/* Shared runtime symbols for the Roc 0.1.0.
 * See roc-lang/roc src/builtins/host_abi.zig at 0.1.0.
 */
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    void *raw;
    size_t length;
} Allocation;

static void fail(const char *message) {
    fprintf(stderr, "%s\n", message);
    exit(1);
}

void *roc_alloc(size_t length, size_t alignment) {
    if (!alignment || (alignment & (alignment - 1))) {
        fail("Invalid Roc allocation alignment");
    }
    if (alignment < _Alignof(Allocation)) alignment = _Alignof(Allocation);
    size_t overhead = sizeof(Allocation) + alignment - 1;
    if (overhead < alignment || length > SIZE_MAX - overhead) {
        fail("Roc allocation size overflow");
    }
    void *raw = malloc(length + overhead);
    if (!raw) fail("Roc allocation failed");
    uintptr_t start = (uintptr_t)raw + sizeof(Allocation);
    void *ptr = (void *)((start + alignment - 1) & ~(uintptr_t)(alignment - 1));
    Allocation *header = (Allocation *)ptr - 1;
    *header = (Allocation){raw, length};
    return ptr;
}

/* A host can give Roc reference-counted values that live in memory the host
 * owns, such as a handle for a GPU buffer. Roc counts references to them
 * like any other heap value and calls roc_dealloc when the last one is gone.
 * A host that claims the address range of that memory is told instead, so
 * it can release what the value stood for. One range per program.
 */
static uintptr_t claimed_start;
static uintptr_t claimed_end;
static void (*claimed_release)(void *ptr);

void roc_runtime_claim(void *start, size_t length, void (*release)(void *ptr)) {
    if (claimed_release) fail("A Roc host can claim only one address range");
    claimed_start = (uintptr_t)start;
    claimed_end = claimed_start + length;
    claimed_release = release;
}

static int claimed(const void *ptr) {
    return (uintptr_t)ptr >= claimed_start && (uintptr_t)ptr < claimed_end;
}

void roc_dealloc(void *ptr, size_t alignment) {
    (void)alignment;
    if (claimed(ptr)) {
        claimed_release(ptr);
        return;
    }
    if (ptr) free(((Allocation *)ptr - 1)->raw);
}

void *roc_realloc(void *ptr, size_t new_length, size_t alignment) {
    if (claimed(ptr)) fail("Roc tried to resize a value the host owns");
    void *next = roc_alloc(new_length, alignment);
    if (ptr) {
        size_t old_length = ((Allocation *)ptr - 1)->length;
        memcpy(next, ptr, old_length < new_length ? old_length : new_length);
        roc_dealloc(ptr, alignment);
    }
    return next;
}

void roc_dbg(const uint8_t *bytes, size_t length) {
    fwrite(bytes, 1, length, stderr);
    fputc('\n', stderr);
}

void roc_expect_failed(const uint8_t *bytes, size_t length) {
    roc_dbg(bytes, length);
    exit(1);
}

void roc_crashed(const uint8_t *bytes, size_t length) {
    roc_dbg(bytes, length);
    exit(1);
}
