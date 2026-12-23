#ifndef MICROPHONE_PCM_QUEUE_H
#define MICROPHONE_PCM_QUEUE_H
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>

enum { MicPCMSlots = 32, MicPCMMaxFrames = 65536 };
_Static_assert(ATOMIC_INT_LOCK_FREE == 2 && sizeof(unsigned) == 4, "Audio callback requires lock-free 32-bit cursors");

typedef struct {
    _Atomic unsigned written, read, failed;
    unsigned capacity, frames[MicPCMSlots];
    int16_t samples[];
} MicPCMQueue;

static inline MicPCMQueue *MicPCMCreate(unsigned capacity) {
    if (capacity == 0 || capacity > MicPCMMaxFrames) return NULL;
    MicPCMQueue *q = calloc(1, sizeof(*q) + (size_t)capacity * MicPCMSlots * sizeof(int16_t));
    if (q) {
        atomic_init(&q->written, 0);
        atomic_init(&q->read, 0);
        atomic_init(&q->failed, 0);
        q->capacity = capacity;
    }
    return q;
}
static inline int16_t *MicPCMWriteSlot(MicPCMQueue *q, unsigned count) {
    unsigned w = atomic_load_explicit(&q->written, memory_order_relaxed);
    if (count == 0 || count > q->capacity || w - atomic_load_explicit(&q->read, memory_order_acquire) == MicPCMSlots) return NULL;
    return q->samples + (size_t)(w % MicPCMSlots) * q->capacity;
}
static inline void MicPCMPublish(MicPCMQueue *q, unsigned count) {
    unsigned w = atomic_load_explicit(&q->written, memory_order_relaxed);
    q->frames[w % MicPCMSlots] = count;
    atomic_store_explicit(&q->written, w + 1, memory_order_release);
}
static inline const int16_t *MicPCMReadSlot(MicPCMQueue *q, unsigned *count) {
    unsigned r = atomic_load_explicit(&q->read, memory_order_relaxed);
    if (r == atomic_load_explicit(&q->written, memory_order_acquire)) return NULL;
    *count = q->frames[r % MicPCMSlots];
    return q->samples + (size_t)(r % MicPCMSlots) * q->capacity;
}
static inline void MicPCMRelease(MicPCMQueue *q) {
    unsigned r = atomic_load_explicit(&q->read, memory_order_relaxed);
    atomic_store_explicit(&q->read, r + 1, memory_order_release);
}
#endif
