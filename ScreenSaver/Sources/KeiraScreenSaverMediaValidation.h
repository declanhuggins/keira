#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Revalidates an untrusted handoff source immediately before media loading.
FOUNDATION_EXPORT BOOL KeiraSSIsSafeRegularFileURL(NSURL *url);

/// Requires ImageIO to decode pixels from the first frame, not merely recognize a container.
FOUNDATION_EXPORT BOOL KeiraSSIsDecodableImageURL(NSURL *url);

/// Cheaply gates local files to Keira's documented AVFoundation container suffixes.
/// Actual decodability is reported asynchronously by AVPlayerItem/AVPlayerLayer.
FOUNDATION_EXPORT BOOL KeiraSSIsSupportedVideoURL(NSURL *url);

NS_ASSUME_NONNULL_END
