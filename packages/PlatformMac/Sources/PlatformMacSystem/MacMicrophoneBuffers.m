#import "PlatformMacSystem.h"
#import "MicrophonePCMQueue.h"

@implementation MacMicrophoneBuffers {
    MicPCMQueue *_queue;
}
- (nullable instancetype)initWithCapacity:(AUAudioFrameCount)capacity {
    if ((self = [super init])) {
        _queue = MicPCMCreate(capacity);
        if (!_queue) return nil;
    }
    return self;
}
- (void)dealloc { free(_queue); }

- (AUInputHandler)handlerWithRender:(AURenderBlock)render {
    return ^(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, AUAudioFrameCount frames, NSInteger bus) {
        MicPCMQueue *q = self->_queue;
        if (bus != 1 || !frames || atomic_load_explicit(&q->failed, memory_order_relaxed)) return;
        int16_t *slot = MicPCMWriteSlot(q, frames);
        if (slot) {
            UInt32 size = frames * sizeof(int16_t);
            AudioBufferList output = { .mNumberBuffers = 1, .mBuffers = {{1, size, slot}} };
            if (render(flags, time, frames, bus, &output, nil) == noErr &&
                output.mNumberBuffers == 1 && output.mBuffers[0].mData == slot &&
                output.mBuffers[0].mNumberChannels == 1 && output.mBuffers[0].mDataByteSize == size) {
                MicPCMPublish(q, frames);
                return;
            }
        }
        atomic_store_explicit(&q->failed, 1, memory_order_release);
    };
}

- (BOOL)failed { return atomic_load_explicit(&_queue->failed, memory_order_acquire) != 0; }
- (nullable NSData *)takeSamples {
    unsigned count;
    const int16_t *samples = MicPCMReadSlot(_queue, &count);
    if (!samples) return nil;
    NSData *data = [NSData dataWithBytes:samples length:(size_t)count * sizeof(*samples)];
    MicPCMRelease(_queue);
    return data;
}
@end
