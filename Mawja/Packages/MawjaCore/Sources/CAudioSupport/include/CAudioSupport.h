#ifndef CAUDIOSUPPORT_H
#define CAUDIOSUPPORT_H
#include <stdint.h>
#include <stdbool.h>

/// Lock-free single-producer / single-consumer ring of interleaved stereo float frames.
/// The producer is the render thread, the consumer is the realtime audio callback.
typedef struct MWRing MWRing;

MWRing *mw_ring_create(int32_t capacityFrames);
void mw_ring_destroy(MWRing *ring);
int32_t mw_ring_available(const MWRing *ring);
int32_t mw_ring_free(const MWRing *ring);
/// Producer side. Returns the number of frames written.
int32_t mw_ring_write(MWRing *ring, const float *left, const float *right, int32_t frames);
/// Consumer side. Missing frames are zero filled. Returns the number of real frames delivered.
int32_t mw_ring_read(MWRing *ring, float *left, float *right, int32_t frames);
/// Producer side: asks the consumer to drop everything written so far (used when seeking).
void mw_ring_request_flush(MWRing *ring);
/// Total number of frames the consumer has taken since creation (excludes flushed frames).
int64_t mw_ring_consumed(const MWRing *ring);
void mw_ring_set_playing(MWRing *ring, bool playing);
bool mw_ring_is_playing(const MWRing *ring);

#endif
