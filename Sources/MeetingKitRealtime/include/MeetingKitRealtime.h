#ifndef MEETING_KIT_REALTIME_H
#define MEETING_KIT_REALTIME_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

CF_ASSUME_NONNULL_BEGIN

/// A ring of mono samples for one writer thread and one reader thread. It never locks, and it
/// allocates only when it is made.
typedef struct MKRing MKRing;

/// Returns NULL when there is no memory. The capacity is rounded up to a power of two.
MKRing *_Nullable MKRingCreate(uint32_t minimumFrames);
void MKRingDestroy(MKRing *_Nullable ring);
uint32_t MKRingCapacity(const MKRing *ring);

/// Writes what fits and returns how many frames that was. The rest is counted as dropped.
uint32_t MKRingWrite(MKRing *ring, const float *samples, uint32_t frames);
/// Averages the channels of interleaved samples while writing.
uint32_t MKRingWriteMixed(MKRing *ring, const float *samples, uint32_t frames, uint32_t channels);
uint32_t MKRingRead(MKRing *ring, float *samples, uint32_t maximumFrames);
uint32_t MKRingAvailable(const MKRing *ring);
uint64_t MKRingDroppedFrames(const MKRing *ring);

/// What the audio thread needs to copy a process tap into a ring.
typedef struct MKTapReader MKTapReader;

MKTapReader *_Nullable MKTapReaderCreate(uint32_t minimumFrames);
/// Stops taking audio and waits up to a second for a callback that is still running. Returns false,
/// and leaves the memory alone, when one never finished: a small leak is better than a crash.
bool MKTapReaderDestroy(MKTapReader *_Nullable reader);
MKRing *MKTapReaderRing(MKTapReader *reader);

/// An AudioDeviceIOProc. The client data is an MKTapReader. The tap's stream comes after any input
/// streams of the output device in the same aggregate device, so the last buffer is the one it reads.
OSStatus MKTapReaderIOProc(AudioObjectID device,
                           const AudioTimeStamp *now,
                           const AudioBufferList *input,
                           const AudioTimeStamp *inputTime,
                           AudioBufferList *output,
                           const AudioTimeStamp *outputTime,
                           void *_Nullable reader);

/// Turns off every input stream of a device but the last, for one IO procedure. A headset's own
/// microphone sits in the same aggregate device as the tap, and it isn't wanted here.
OSStatus MKUseOnlyLastInputStream(AudioObjectID device, AudioDeviceIOProcID procedure, uint32_t streams);

#ifdef __OBJC__
/// Runs the block and returns the reason of an Objective-C exception, or nil. AVAudioEngine raises
/// one when a device disappears at the wrong moment, and Swift can't catch it.
NSString *_Nullable MKReasonOfException(void (NS_NOESCAPE ^block)(void));
#endif

CF_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif

#endif
