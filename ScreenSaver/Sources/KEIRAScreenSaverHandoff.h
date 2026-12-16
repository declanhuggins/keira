#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const KEIRASSScreenSaverHandoffErrorDomain;

typedef NS_ERROR_ENUM(KEIRASSScreenSaverHandoffErrorDomain, KEIRASSScreenSaverHandoffError) {
    KEIRASSScreenSaverHandoffErrorInvalidDocument = 1,
    KEIRASSScreenSaverHandoffErrorUnsupportedSchema = 2,
};

typedef NS_ENUM(NSInteger, KEIRASSWallpaperKind) {
    KEIRASSWallpaperKindImage,
    KEIRASSWallpaperKindVideo,
};

/// The deliberately small, versioned contract shared with the Keira app.
///
/// A screen saver host must never execute Wallpaper Engine project code. It
/// only receives a local image or video file that the app has already selected.
@interface KEIRASSScreenSaverHandoff : NSObject

@property(nonatomic, readonly) KEIRASSWallpaperKind kind;
@property(nonatomic, copy, readonly) NSURL *sourceURL;
/// Optional validated still image used when AVFoundation rejects a video.
@property(nonatomic, copy, nullable, readonly) NSURL *fallbackSourceURL;
@property(nonatomic, copy, readonly) NSString *scaling;

+ (nullable instancetype)handoffFromData:(NSData *)data
                                   error:(NSError * _Nullable * _Nullable)error;

@end

@interface KEIRASSScreenSaverHandoffStore : NSObject

@property(class, nonatomic, readonly) NSURL *defaultFileURL;
@property(nonatomic, copy, readonly) NSURL *fileURL;
@property(nonatomic, copy, nullable, readonly) NSURL *fallbackFileURL;

- (instancetype)init;
- (instancetype)initWithFileURL:(NSURL *)fileURL;
- (instancetype)initWithFileURL:(NSURL *)fileURL
                fallbackFileURL:(nullable NSURL *)fallbackFileURL NS_DESIGNATED_INITIALIZER;

/// Returns nil without an error when no handoff exists yet.
- (nullable KEIRASSScreenSaverHandoff *)readHandoffWithError:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
