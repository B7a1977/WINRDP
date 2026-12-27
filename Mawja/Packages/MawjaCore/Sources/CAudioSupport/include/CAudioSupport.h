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
/// `hostTime` is remembered for the first frame delivered after `mw_ring_set_playing(true)`.
int32_t mw_ring_read(MWRing *ring, float *left, float *right, int32_t frames, uint64_t hostTime);
/// Producer side: asks the consumer to drop everything written so far (used when seeking).
void mw_ring_request_flush(MWRing *ring);
/// Absolute index of the next frame the consumer will take, and of the next frame to be written.
int64_t mw_ring_read_index(const MWRing *ring);
int64_t mw_ring_write_index(const MWRing *ring);
/// 0 until audio has started flowing.
uint64_t mw_ring_start_host_time(const MWRing *ring);
/// Peak and mean square of what was played since the last call, then clears them.
void mw_ring_take_levels(MWRing *ring, float *peakLeft, float *peakRight, float *rmsLeft, float *rmsRight);
void mw_ring_set_playing(MWRing *ring, bool playing);
bool mw_ring_is_playing(const MWRing *ring);

#endif
