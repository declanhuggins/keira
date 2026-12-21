#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Captures the macOS system output mix and exposes Wallpaper Engine's
/// 64-left + 64-right frequency layout. Capture starts only while at least one
/// opted-in wallpaper has registered an audio listener.
@interface KeiraSystemAudioSpectrumMonitor : NSObject

+ (instancetype)sharedMonitor;

/// Retains one consumer and starts the Core Audio process tap when necessary.
/// Returns NO when capture is unavailable or permission has not been granted.
- (BOOL)beginConsuming;
- (void)endConsuming;

/// Writes exactly 128 normalized spectrum values when count permits. The
/// first 64 are the left channel; the second 64 are the right channel.
- (BOOL)copyLatestSpectrum:(float*)values count:(NSUInteger)count;

/// Uses the same lease and channel layout with scene-specific analysis.
- (BOOL)copyLatestSceneSpectrum:(float*)values count:(NSUInteger)count;

@property(nonatomic, readonly, nullable) NSString* lastError;

@end

NS_ASSUME_NONNULL_END
