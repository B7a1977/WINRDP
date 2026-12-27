#include "CAudioSupport.h"
#include <stdatomic.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

struct MWRing {
    float *left;
    float *right;
    int64_t capacity;
    _Atomic int64_t writeIndex;
    _Atomic int64_t readIndex;
    _Atomic int64_t flushIndex;
    _Atomic uint64_t startHost;
    _Atomic float peakL, peakR, rmsL, rmsR;
    _Atomic bool playing;
};

MWRing *mw_ring_create(int32_t capacityFrames) {
    MWRing *r = calloc(1, sizeof(MWRing));
    r->capacity = capacityFrames;
    r->left = calloc((size_t)capacityFrames, sizeof(float));
    r->right = calloc((size_t)capacityFrames, sizeof(float));
    return r;
}

void mw_ring_destroy(MWRing *r) {
    if (!r) return;
    free(r->left);
    free(r->right);
    free(r);
}

static int64_t effective_read(const MWRing *r) {
    int64_t rd = atomic_load_explicit(&r->readIndex, memory_order_acquire);
    int64_t fl = atomic_load_explicit(&r->flushIndex, memory_order_acquire);
    return fl > rd ? fl : rd;
}

int32_t mw_ring_available(const MWRing *r) {
    int64_t w = atomic_load_explicit(&r->writeIndex, memory_order_acquire);
    return (int32_t)(w - effective_read(r));
}

/* Free space is based on the true read index: flushed frames are only reusable once the
   consumer has moved past them, otherwise it could read memory while it is overwritten. */
int32_t mw_ring_free(const MWRing *r) {
    int64_t w = atomic_load_explicit(&r->writeIndex, memory_order_relaxed);
    int64_t rd = atomic_load_explicit(&r->readIndex, memory_order_acquire);
    return (int32_t)(r->capacity - (w - rd));
}

int32_t mw_ring_write(MWRing *r, const float *left, const float *right, int32_t frames) {
    int32_t space = mw_ring_free(r);
    if (frames > space) frames = space;
    int64_t w = atomic_load_explicit(&r->writeIndex, memory_order_relaxed);
    int64_t at = w % r->capacity;
    int64_t first = r->capacity - at;
    if (first > frames) first = frames;
    memcpy(r->left + at, left, (size_t)first * sizeof(float));
    memcpy(r->right + at, right, (size_t)first * sizeof(float));
    memcpy(r->left, left + first, (size_t)(frames - first) * sizeof(float));
    memcpy(r->right, right + first, (size_t)(frames - first) * sizeof(float));
    atomic_store_explicit(&r->writeIndex, w + frames, memory_order_release);
    return frames;
}

static void hold_max(_Atomic float *slot, float v) {
    if (v > atomic_load_explicit(slot, memory_order_relaxed)) atomic_store_explicit(slot, v, memory_order_relaxed);
}

int32_t mw_ring_read(MWRing *r, float *left, float *right, int32_t frames, uint64_t hostTime) {
    int64_t rd = effective_read(r);
    int64_t w = atomic_load_explicit(&r->writeIndex, memory_order_acquire);
    int64_t n = 0;
    if (atomic_load_explicit(&r->playing, memory_order_acquire)) {
        n = w - rd;
        if (n > frames) n = frames;
        int64_t at = rd % r->capacity;
        int64_t first = r->capacity - at;
        if (first > n) first = n;
        memcpy(left, r->left + at, (size_t)first * sizeof(float));
        memcpy(right, r->right + at, (size_t)first * sizeof(float));
        memcpy(left + first, r->left, (size_t)(n - first) * sizeof(float));
        memcpy(right + first, r->right, (size_t)(n - first) * sizeof(float));
    }
    if (n < frames) {
        memset(left + n, 0, (size_t)(frames - n) * sizeof(float));
        memset(right + n, 0, (size_t)(frames - n) * sizeof(float));
    }
    atomic_store_explicit(&r->readIndex, rd + n, memory_order_release);
    if (n > 0) {
        if (atomic_load_explicit(&r->startHost, memory_order_relaxed) == 0) {
            atomic_store_explicit(&r->startHost, hostTime, memory_order_release);
        }
        float pl = 0, pr = 0, sl = 0, sr = 0;
        for (int64_t i = 0; i < n; i++) {
            float a = left[i], b = right[i];
            pl = fmaxf(pl, fabsf(a));
            pr = fmaxf(pr, fabsf(b));
            sl += a * a;
            sr += b * b;
        }
        hold_max(&r->peakL, pl);
        hold_max(&r->peakR, pr);
        hold_max(&r->rmsL, sqrtf(sl / (float)n));
        hold_max(&r->rmsR, sqrtf(sr / (float)n));
    }
    return (int32_t)n;
}

void mw_ring_request_flush(MWRing *r) {
    int64_t w = atomic_load_explicit(&r->writeIndex, memory_order_relaxed);
    atomic_store_explicit(&r->flushIndex, w, memory_order_release);
}

int64_t mw_ring_read_index(const MWRing *r) { return effective_read(r); }

int64_t mw_ring_write_index(const MWRing *r) {
    return atomic_load_explicit(&r->writeIndex, memory_order_acquire);
}

uint64_t mw_ring_start_host_time(const MWRing *r) {
    return atomic_load_explicit(&r->startHost, memory_order_acquire);
}

void mw_ring_take_levels(MWRing *r, float *pl, float *pr, float *rl, float *rr) {
    *pl = atomic_exchange(&r->peakL, 0.0f);
    *pr = atomic_exchange(&r->peakR, 0.0f);
    *rl = atomic_exchange(&r->rmsL, 0.0f);
    *rr = atomic_exchange(&r->rmsR, 0.0f);
}

void mw_ring_set_playing(MWRing *r, bool playing) {
    if (playing) atomic_store_explicit(&r->startHost, 0, memory_order_relaxed);
    atomic_store_explicit(&r->playing, playing, memory_order_release);
}

bool mw_ring_is_playing(const MWRing *r) {
    return atomic_load_explicit(&r->playing, memory_order_acquire);
}
