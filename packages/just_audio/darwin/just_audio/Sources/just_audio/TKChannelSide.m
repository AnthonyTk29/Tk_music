#import "./include/just_audio/TKChannelSide.h"
#import <AudioToolbox/AudioToolbox.h>
#import <MediaToolbox/MediaToolbox.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>

// Lo que comparten los hilos de audio. Se cuentan las referencias porque un
// tap puede vivir un poco más que el reproductor.
typedef struct {
    atomic_int side;
    atomic_int references;
} TKSharedSide;

// Lo propio de cada canción.
typedef struct {
    TKSharedSide *shared;
    BOOL supported;
    BOOL interleaved;
    UInt32 channels;
} TKTapContext;

static void TKRelease(TKSharedSide *shared) {
    if (atomic_fetch_sub(&shared->references, 1) == 1) free(shared);
}

static void TKTapInit(MTAudioProcessingTapRef tap, void *clientInfo, void **tapStorageOut) {
    TKTapContext *context = calloc(1, sizeof(TKTapContext));
    context->shared = (TKSharedSide *)clientInfo;
    *tapStorageOut = context;
}

static void TKTapFinalize(MTAudioProcessingTapRef tap) {
    TKTapContext *context = (TKTapContext *)MTAudioProcessingTapGetStorage(tap);
    TKRelease(context->shared);
    free(context);
}

static void TKTapPrepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames, const AudioStreamBasicDescription *format) {
    TKTapContext *context = (TKTapContext *)MTAudioProcessingTapGetStorage(tap);
    context->channels = format->mChannelsPerFrame;
    context->interleaved = (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0;
    context->supported = format->mFormatID == kAudioFormatLinearPCM
        && (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0
        && format->mBitsPerChannel == 32
        && format->mChannelsPerFrame == 2;
}

static void TKTapUnprepare(MTAudioProcessingTapRef tap) {
}

static void TKTapProcess(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags,
                         AudioBufferList *buffers, CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, NULL, framesOut);
    if (status != noErr) return;
    TKTapContext *context = (TKTapContext *)MTAudioProcessingTapGetStorage(tap);
    int side = atomic_load_explicit(&context->shared->side, memory_order_relaxed);
    if (side == 0 || !context->supported) return;
    UInt32 keep = side == 1 ? 0 : 1;
    if (context->interleaved) {
        if (buffers->mNumberBuffers < 1) return;
        float *samples = (float *)buffers->mBuffers[0].mData;
        if (!samples) return;
        CMItemCount count = MIN((CMItemCount)(buffers->mBuffers[0].mDataByteSize / (2 * sizeof(float))), *framesOut);
        for (CMItemCount i = 0; i < count; i++) {
            samples[2 * i + (1 - keep)] = samples[2 * i + keep];
        }
    } else {
        if (buffers->mNumberBuffers < 2) return;
        AudioBuffer from = buffers->mBuffers[keep];
        AudioBuffer to = buffers->mBuffers[1 - keep];
        if (!from.mData || !to.mData) return;
        memcpy(to.mData, from.mData, MIN(from.mDataByteSize, to.mDataByteSize));
    }
}

@implementation TKChannelSide {
    TKSharedSide *_shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _shared = calloc(1, sizeof(TKSharedSide));
        atomic_init(&_shared->side, 0);
        atomic_init(&_shared->references, 1);
    }
    return self;
}

- (void)dealloc {
    TKRelease(_shared);
}

- (int)side {
    return atomic_load(&_shared->side);
}

- (void)setSide:(int)side {
    atomic_store(&_shared->side, side);
}

- (void)attachToItem:(AVPlayerItem *)item {
    if (self.side == 0 || !item || item.audioMix) return;
    AVAssetTrack *track = [item.asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if (!track) return;

    MTAudioProcessingTapCallbacks callbacks;
    memset(&callbacks, 0, sizeof(callbacks));
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.clientInfo = _shared;
    callbacks.init = TKTapInit;
    callbacks.finalize = TKTapFinalize;
    callbacks.prepare = TKTapPrepare;
    callbacks.unprepare = TKTapUnprepare;
    callbacks.process = TKTapProcess;

    atomic_fetch_add(&_shared->references, 1);
    MTAudioProcessingTapRef tap = NULL;
    OSStatus status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                 kMTAudioProcessingTapCreationFlag_PostEffects, &tap);
    if (status != noErr || !tap) {
        TKRelease(_shared);
        return;
    }
    AVMutableAudioMixInputParameters *parameters =
        [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    parameters.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[parameters];
    item.audioMix = mix;
}

@end
