#import <Foundation/Foundation.h>

#import "KEIRAScreenSaverHandoff.h"
#import "KEIRAScreenSaverMediaValidation.h"

static NSData *KEIRASSJSON(NSString *json) {
    return [json dataUsingEncoding:NSUTF8StringEncoding];
}

static void KEIRASSRequire(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void KEIRASSExpectInvalid(NSString *json, NSInteger expectedCode) {
    NSError *error = nil;
    KEIRASSScreenSaverHandoff *handoff = [KEIRASSScreenSaverHandoff handoffFromData:KEIRASSJSON(json)
                                                                              error:&error];
    KEIRASSRequire(handoff == nil, @"invalid JSON unexpectedly produced a handoff");
    KEIRASSRequire([error.domain isEqualToString:KEIRASSScreenSaverHandoffErrorDomain],
                @"invalid handoff returned the wrong error domain");
    KEIRASSRequire(error.code == expectedCode, @"invalid handoff returned the wrong error code");
}

int main(void) {
    @autoreleasepool {
        KEIRASSRequire(
            [KEIRASSScreenSaverHandoffStore.defaultFileURL.path
                containsString:@"/Application Support/Keira/ScreenSaver/"],
            @"the canonical handoff path is not KEIRA-branded"
        );
        NSError *error = nil;
        KEIRASSScreenSaverHandoff *image = [KEIRASSScreenSaverHandoff handoffFromData:KEIRASSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/wallpaper.png\",\"scaling\":\"fill\"}"
        ) error:&error];
        KEIRASSRequire(image != nil, error.localizedDescription ?: @"valid image handoff failed");
        KEIRASSRequire(image.kind == KEIRASSWallpaperKindImage, @"image kind was not preserved");
        KEIRASSRequire([image.sourceURL.path isEqualToString:@"/tmp/wallpaper.png"],
                    @"image source path was not preserved");
        KEIRASSRequire([image.scaling isEqualToString:@"fill"], @"image scaling was not preserved");
        KEIRASSScreenSaverHandoff *scenePreview = [KEIRASSScreenSaverHandoff handoffFromData:KEIRASSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/preview.jpg\",\"scaling\":\"fit\"}"
        ) error:&error];
        KEIRASSRequire(scenePreview != nil, error.localizedDescription ?: @"valid Scene preview failed");
        KEIRASSRequire(scenePreview.kind == KEIRASSWallpaperKindImage,
                       @"Scene preview was not constrained to image presentation");

        KEIRASSScreenSaverHandoff *video = [KEIRASSScreenSaverHandoff handoffFromData:KEIRASSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"video\",\"sourcePath\":\"/tmp/wallpaper.mp4\",\"fallbackSourcePath\":\"/tmp/preview.jpg\",\"scaling\":\"stretch\"}"
        ) error:&error];
        KEIRASSRequire(video != nil, error.localizedDescription ?: @"valid video handoff failed");
        KEIRASSRequire(video.kind == KEIRASSWallpaperKindVideo, @"video kind was not preserved");
        KEIRASSRequire([video.fallbackSourceURL.path isEqualToString:@"/tmp/preview.jpg"],
                       @"video fallback path was not preserved");
        KEIRASSRequire([video.scaling isEqualToString:@"stretch"], @"video scaling was not preserved");

        KEIRASSExpectInvalid(@"[]", KEIRASSScreenSaverHandoffErrorInvalidDocument);
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":2,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorUnsupportedSchema
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":true,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":1.5,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"scene\",\"sourcePath\":\"/tmp/scene.pkg\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"relative.png\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"video\",\"sourcePath\":\"/tmp/a.mp4\",\"fallbackSourcePath\":\"relative.png\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"fallbackSourcePath\":\"/tmp/b.png\",\"scaling\":\"fill\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );
        KEIRASSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"tile\"}",
            KEIRASSScreenSaverHandoffErrorInvalidDocument
        );

        NSURL *missingURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        KEIRASSScreenSaverHandoffStore *store = [[KEIRASSScreenSaverHandoffStore alloc]
            initWithFileURL:missingURL];
        error = nil;
        KEIRASSRequire([store readHandoffWithError:&error] == nil,
                    @"a missing handoff should produce no selection");
        KEIRASSRequire(error == nil, @"a missing handoff should not be an error");

        NSURL *fallbackURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSData *fallbackData = KEIRASSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/legacy.png\",\"scaling\":\"fit\"}"
        );
        KEIRASSRequire([fallbackData writeToURL:fallbackURL atomically:YES],
                       @"could not create fallback handoff fixture");
        store = [[KEIRASSScreenSaverHandoffStore alloc] initWithFileURL:missingURL
                                                       fallbackFileURL:fallbackURL];
        KEIRASSScreenSaverHandoff *fallback = [store readHandoffWithError:&error];
        KEIRASSRequire([fallback.sourceURL.path isEqualToString:@"/tmp/legacy.png"],
                       @"alternate handoff fallback was not read");

        NSURL *canonicalURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSData *canonicalData = KEIRASSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/current.png\",\"scaling\":\"fill\"}"
        );
        KEIRASSRequire([canonicalData writeToURL:canonicalURL atomically:YES],
                       @"could not create canonical handoff fixture");
        store = [[KEIRASSScreenSaverHandoffStore alloc] initWithFileURL:canonicalURL
                                                       fallbackFileURL:fallbackURL];
        KEIRASSScreenSaverHandoff *current = [store readHandoffWithError:&error];
        KEIRASSRequire([current.sourceURL.path isEqualToString:@"/tmp/current.png"],
                       @"stale alternate handoff shadowed the canonical writer");

        NSURL *symlinkURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        KEIRASSRequire([NSFileManager.defaultManager createSymbolicLinkAtURL:symlinkURL
                                                         withDestinationURL:canonicalURL
                                                                      error:&error],
                       @"could not create handoff symlink fixture");
        store = [[KEIRASSScreenSaverHandoffStore alloc] initWithFileURL:symlinkURL];
        error = nil;
        KEIRASSRequire([store readHandoffWithError:&error] == nil,
                       @"a symlinked handoff was unexpectedly accepted");
        KEIRASSRequire(error.code == KEIRASSScreenSaverHandoffErrorInvalidDocument,
                       @"a symlinked handoff returned the wrong error");

        NSURL *oversizedURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSMutableData *oversizedData = [NSMutableData dataWithLength:(64 * 1024) + 1];
        KEIRASSRequire([oversizedData writeToURL:oversizedURL atomically:YES],
                       @"could not create oversized handoff fixture");
        store = [[KEIRASSScreenSaverHandoffStore alloc] initWithFileURL:oversizedURL];
        error = nil;
        KEIRASSRequire([store readHandoffWithError:&error] == nil,
                       @"an oversized handoff was unexpectedly accepted");
        KEIRASSRequire(error.code == KEIRASSScreenSaverHandoffErrorInvalidDocument,
                       @"an oversized handoff returned the wrong error");

        NSURL *mediaDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                            isDirectory:YES];
        KEIRASSRequire([NSFileManager.defaultManager createDirectoryAtURL:mediaDirectory
                                               withIntermediateDirectories:YES
                                                                attributes:nil
                                                                     error:&error],
                       @"could not create media validation fixtures");
        NSURL *invalidVideoURL = [mediaDirectory URLByAppendingPathComponent:@"unsupported.wmv"];
        KEIRASSRequire([[@"not a playable video" dataUsingEncoding:NSUTF8StringEncoding]
            writeToURL:invalidVideoURL atomically:YES],
            @"could not create invalid video fixture");
        KEIRASSRequire(!KEIRASSIsSupportedVideoURL(invalidVideoURL),
                       @"unsupported WMV passed the supported-container gate");
        NSURL *invalidMP4URL = [mediaDirectory URLByAppendingPathComponent:@"invalid.mp4"];
        KEIRASSRequire([[ @"not actually media" dataUsingEncoding:NSUTF8StringEncoding]
            writeToURL:invalidMP4URL atomically:YES],
            @"could not create supported-container fixture");
        KEIRASSRequire(KEIRASSIsSupportedVideoURL(invalidMP4URL),
                       @"the video gate synchronously rejected a supported container suffix");

        NSData *pngData = [[NSData alloc] initWithBase64EncodedString:
            @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            options:0];
        NSURL *previewURL = [mediaDirectory URLByAppendingPathComponent:@"preview.png"];
        KEIRASSRequire([pngData writeToURL:previewURL atomically:YES],
                       @"could not create preview image fixture");
        KEIRASSRequire(KEIRASSIsDecodableImageURL(previewURL),
                       @"valid preview image was not accepted");
        NSURL *previewSymlinkURL = [mediaDirectory URLByAppendingPathComponent:@"preview-link.png"];
        KEIRASSRequire([NSFileManager.defaultManager createSymbolicLinkAtURL:previewSymlinkURL
                                                         withDestinationURL:previewURL
                                                                      error:&error],
                       @"could not create preview symlink fixture");
        KEIRASSRequire(!KEIRASSIsDecodableImageURL(previewSymlinkURL),
                       @"symlinked preview image was unexpectedly accepted");

        [NSFileManager.defaultManager removeItemAtURL:symlinkURL error:nil];
        [NSFileManager.defaultManager removeItemAtURL:oversizedURL error:nil];
        [NSFileManager.defaultManager removeItemAtURL:canonicalURL error:nil];
        [NSFileManager.defaultManager removeItemAtURL:fallbackURL error:nil];
        [NSFileManager.defaultManager removeItemAtURL:mediaDirectory error:nil];

        puts("HandoffTests: passed");
    }
    return 0;
}
