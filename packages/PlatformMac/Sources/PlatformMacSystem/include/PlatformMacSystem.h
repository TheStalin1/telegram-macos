#import <CoreGraphics/CoreGraphics.h>
#import <AudioToolbox/AUAudioUnit.h>
#import <Foundation/Foundation.h>

@class CALayer;

NS_ASSUME_NONNULL_BEGIN

@interface MacSystem : NSObject
+ (NSString *)deviceModelName;
+ (NSArray<NSString *> *)keyboardLanguages;
+ (nullable NSString *)keyboardLanguage;
+ (nullable NSObject *)layerFilter:(NSString *)type;
+ (nullable CALayer *)backdropLayer;
+ (NSTimeInterval)idleTime;
+ (BOOL)setCaptureExclusion:(CGRect)rect windowNumber:(NSInteger)windowNumber;
@end

@interface MacMicrophoneBuffers : NSObject
- (nullable instancetype)initWithCapacity:(AUAudioFrameCount)capacity NS_SWIFT_NAME(init(capacity:));
- (AUInputHandler)handlerWithRender:(AURenderBlock)render NS_SWIFT_NAME(handler(render:));
- (nullable NSData *)takeSamples NS_SWIFT_NAME(takeSamples());
@property(nonatomic, readonly) BOOL failed;
@end

@interface MacPreviewTransition : NSObject
- (nullable id)transitionImage;
@end

NS_ASSUME_NONNULL_END
