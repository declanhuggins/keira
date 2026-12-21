// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Stateful scene analysis only. No recording, device access or PCM retention.
/// Call serially with the latest 2048 samples per channel at 30 Hz.
@interface KEIRASceneSpectrumAnalyzer : NSObject

- (BOOL)analyzeLeft:(const float*)left
              right:(const float*)right
             frames:(NSUInteger)frames
         sampleRate:(double)sampleRate
             values:(float*)values
              count:(NSUInteger)count;

@end

NS_ASSUME_NONNULL_END
