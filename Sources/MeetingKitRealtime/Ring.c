#include "MeetingKitRealtime.h"

#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct MKRing {
    float *samples;
    uint32_t capacity;
    uint32_t mask;
    // Counted in frames since the start. They only grow, so full and empty can't be confused.
    _Atomic uint64_t written;
    _Atomic uint64_t read;
    _Atomic uint64_t dropped;
};

MKRing *MKRingCreate(uint32_t minimumFrames) {
    if (minimumFrames == 0 || minimumFrames > (1u << 28)) { return NULL; }
    uint32_t capacity = 1;
    while (capacity < minimumFrames) { capacity <<= 1; }
    MKRing *ring = calloc(1, sizeof(MKRing));
    if (ring == NULL) { return NULL; }
    ring->samples = calloc(capacity, sizeof(float));
    if (ring->samples == NULL) {
        free(ring);
        return NULL;
    }
    ring->capacity = capacity;
    ring->mask = capacity - 1;
    atomic_init(&ring->written, 0);
    atomic_init(&ring->read, 0);
    atomic_init(&ring->dropped, 0);
    return ring;
}

void MKRingDestroy(MKRing *ring) {
    if (ring == NULL) { return; }
    free(ring->samples);
    free(ring);
}

uint32_t MKRingCapacity(const MKRing *ring) { return ring->capacity; }

uint32_t MKRingWriteMixed(MKRing *ring, const float *samples, uint32_t frames, uint32_t channels) {
    if (channels == 0) { return 0; }
    uint64_t written = atomic_load_explicit(&ring->written, memory_order_relaxed);
    uint64_t read = atomic_load_explicit(&ring->read, memory_order_acquire);
    uint32_t space = ring->capacity - (uint32_t)(written - read);
    uint32_t count = frames < space ? frames : space;
    if (channels == 1) {
        uint32_t position = (uint32_t)written & ring->mask;
        uint32_t first = ring->capacity - position;
        if (first > count) { first = count; }
        memcpy(ring->samples + position, samples, first * sizeof(float));
        memcpy(ring->samples, samples + first, (count - first) * sizeof(float));
    } else {
        const float scale = 1.0f / (float)channels;
        for (uint32_t frame = 0; frame < count; frame++) {
            float sum = 0;
            for (uint32_t channel = 0; channel < channels; channel++) {
                sum += samples[(size_t)frame * channels + channel];
            }
            ring->samples[(uint32_t)(written + frame) & ring->mask] = sum * scale;
        }
    }
    atomic_store_explicit(&ring->written, written + count, memory_order_release);
    if (count < frames) {
        atomic_fetch_add_explicit(&ring->dropped, frames - count, memory_order_relaxed);
    }
    return count;
}

uint32_t MKRingWrite(MKRing *ring, const float *samples, uint32_t frames) {
    return MKRingWriteMixed(ring, samples, frames, 1);
}

uint32_t MKRingAvailable(const MKRing *ring) {
    uint64_t read = atomic_load_explicit(&ring->read, memory_order_relaxed);
    uint64_t written = atomic_load_explicit(&ring->written, memory_order_acquire);
    return (uint32_t)(written - read);
}

uint32_t MKRingRead(MKRing *ring, float *samples, uint32_t maximumFrames) {
    uint64_t read = atomic_load_explicit(&ring->read, memory_order_relaxed);
    uint64_t written = atomic_load_explicit(&ring->written, memory_order_acquire);
    uint32_t available = (uint32_t)(written - read);
    uint32_t count = maximumFrames < available ? maximumFrames : available;
    uint32_t position = (uint32_t)read & ring->mask;
    uint32_t first = ring->capacity - position;
    if (first > count) { first = count; }
    memcpy(samples, ring->samples + position, first * sizeof(float));
    memcpy(samples + first, ring->samples, (count - first) * sizeof(float));
    atomic_store_explicit(&ring->read, read + count, memory_order_release);
    return count;
}

uint64_t MKRingDroppedFrames(const MKRing *ring) {
    return atomic_load_explicit(&ring->dropped, memory_order_relaxed);
}

struct MKTapReader {
    MKRing *ring;
    atomic_bool active;
    _Atomic int32_t running;
};

MKTapReader *MKTapReaderCreate(uint32_t minimumFrames) {
    MKTapReader *reader = calloc(1, sizeof(MKTapReader));
    if (reader == NULL) { return NULL; }
    reader->ring = MKRingCreate(minimumFrames);
    if (reader->ring == NULL) {
        free(reader);
        return NULL;
    }
    atomic_init(&reader->active, true);
    atomic_init(&reader->running, 0);
    return reader;
}

bool MKTapReaderDestroy(MKTapReader *reader) {
    if (reader == NULL) { return true; }
    atomic_store(&reader->active, false);
    for (int attempt = 0; atomic_load(&reader->running) != 0; attempt++) {
        if (attempt == 1000) { return false; }
        usleep(1000);
    }
    MKRingDestroy(reader->ring);
    free(reader);
    return true;
}

MKRing *MKTapReaderRing(MKTapReader *reader) { return reader->ring; }

OSStatus MKTapReaderIOProc(AudioObjectID device,
                           const AudioTimeStamp *now,
                           const AudioBufferList *input,
                           const AudioTimeStamp *inputTime,
                           AudioBufferList *output,
                           const AudioTimeStamp *outputTime,
                           void *client) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    // The aggregate device may have an output side. We never play anything through it.
    if (output != NULL) {
        for (UInt32 index = 0; index < output->mNumberBuffers; index++) {
            AudioBuffer *buffer = &output->mBuffers[index];
            if (buffer->mData != NULL) { memset(buffer->mData, 0, buffer->mDataByteSize); }
        }
    }
    MKTapReader *reader = client;
    if (reader == NULL) { return noErr; }
    atomic_fetch_add(&reader->running, 1);
    if (atomic_load(&reader->active) && input != NULL && input->mNumberBuffers > 0) {
        const AudioBuffer *buffer = &input->mBuffers[input->mNumberBuffers - 1];
        if (buffer->mData != NULL && buffer->mNumberChannels > 0) {
            uint32_t frames = buffer->mDataByteSize / ((uint32_t)sizeof(float) * buffer->mNumberChannels);
            MKRingWriteMixed(reader->ring, buffer->mData, frames, buffer->mNumberChannels);
        }
    }
    atomic_fetch_sub(&reader->running, 1);
    return noErr;
}

OSStatus MKUseOnlyLastInputStream(AudioObjectID device, AudioDeviceIOProcID procedure, uint32_t streams) {
    if (streams < 2) { return noErr; }
    UInt32 size = (UInt32)(offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + streams * sizeof(UInt32));
    AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
    if (usage == NULL) { return kAudio_MemFullError; }
    usage->mIOProc = (void *)procedure;
    usage->mNumberStreams = streams;
    usage->mStreamIsOn[streams - 1] = 1;
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain
    };
    OSStatus status = AudioObjectSetPropertyData(device, &address, 0, NULL, size, usage);
    free(usage);
    return status;
}
