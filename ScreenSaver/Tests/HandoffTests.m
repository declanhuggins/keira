#import <Foundation/Foundation.h>

#import "KeiraScreenSaverHandoff.h"
#import "KeiraScreenSaverMediaValidation.h"

static NSData *KeiraSSJSON(NSString *json) {
    return [json dataUsingEncoding:NSUTF8StringEncoding];
}

static void KeiraSSRequire(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void KeiraSSExpectInvalid(NSString *json, NSInteger expectedCode) {
    NSError *error = nil;
    KeiraSSScreenSaverHandoff *handoff = [KeiraSSScreenSaverHandoff handoffFromData:KeiraSSJSON(json)
                                                                              error:&error];
    KeiraSSRequire(handoff == nil, @"invalid JSON unexpectedly produced a handoff");
    KeiraSSRequire([error.domain isEqualToString:KeiraSSScreenSaverHandoffErrorDomain],
                @"invalid handoff returned the wrong error domain");
    KeiraSSRequire(error.code == expectedCode, @"invalid handoff returned the wrong error code");
}

int main(void) {
    @autoreleasepool {
        KeiraSSRequire(
            [KeiraSSScreenSaverHandoffStore.defaultFileURL.path
                containsString:@"/Application Support/Keira/ScreenSaver/"],
            @"the canonical handoff path is not Keira-branded"
        );
        NSError *error = nil;
        KeiraSSScreenSaverHandoff *image = [KeiraSSScreenSaverHandoff handoffFromData:KeiraSSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/wallpaper.png\",\"scaling\":\"fill\"}"
        ) error:&error];
        KeiraSSRequire(image != nil, error.localizedDescription ?: @"valid image handoff failed");
        KeiraSSRequire(image.kind == KeiraSSWallpaperKindImage, @"image kind was not preserved");
        KeiraSSRequire([image.sourceURL.path isEqualToString:@"/tmp/wallpaper.png"],
                    @"image source path was not preserved");
        KeiraSSRequire([image.scaling isEqualToString:@"fill"], @"image scaling was not preserved");
        KeiraSSScreenSaverHandoff *scenePreview = [KeiraSSScreenSaverHandoff handoffFromData:KeiraSSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/preview.jpg\",\"scaling\":\"fit\"}"
        ) error:&error];
        KeiraSSRequire(scenePreview != nil, error.localizedDescription ?: @"valid Scene preview failed");
        KeiraSSRequire(scenePreview.kind == KeiraSSWallpaperKindImage,
                       @"Scene preview was not constrained to image presentation");

        KeiraSSScreenSaverHandoff *video = [KeiraSSScreenSaverHandoff handoffFromData:KeiraSSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"video\",\"sourcePath\":\"/tmp/wallpaper.mp4\",\"fallbackSourcePath\":\"/tmp/preview.jpg\",\"scaling\":\"stretch\"}"
        ) error:&error];
        KeiraSSRequire(video != nil, error.localizedDescription ?: @"valid video handoff failed");
        KeiraSSRequire(video.kind == KeiraSSWallpaperKindVideo, @"video kind was not preserved");
        KeiraSSRequire([video.fallbackSourceURL.path isEqualToString:@"/tmp/preview.jpg"],
                       @"video fallback path was not preserved");
        KeiraSSRequire([video.scaling isEqualToString:@"stretch"], @"video scaling was not preserved");

        KeiraSSExpectInvalid(@"[]", KeiraSSScreenSaverHandoffErrorInvalidDocument);
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":2,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorUnsupportedSchema
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":true,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":1.5,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"scene\",\"sourcePath\":\"/tmp/scene.pkg\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"relative.png\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"video\",\"sourcePath\":\"/tmp/a.mp4\",\"fallbackSourcePath\":\"relative.png\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"fallbackSourcePath\":\"/tmp/b.png\",\"scaling\":\"fill\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );
        KeiraSSExpectInvalid(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/a.png\",\"scaling\":\"tile\"}",
            KeiraSSScreenSaverHandoffErrorInvalidDocument
        );

        NSURL *missingURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        KeiraSSScreenSaverHandoffStore *store = [[KeiraSSScreenSaverHandoffStore alloc]
            initWithFileURL:missingURL];
        error = nil;
        KeiraSSRequire([store readHandoffWithError:&error] == nil,
                    @"a missing handoff should produce no selection");
        KeiraSSRequire(error == nil, @"a missing handoff should not be an error");

        NSURL *fallbackURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSData *fallbackData = KeiraSSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/legacy.png\",\"scaling\":\"fit\"}"
        );
        KeiraSSRequire([fallbackData writeToURL:fallbackURL atomically:YES],
                       @"could not create fallback handoff fixture");
        store = [[KeiraSSScreenSaverHandoffStore alloc] initWithFileURL:missingURL
                                                       fallbackFileURL:fallbackURL];
        KeiraSSScreenSaverHandoff *fallback = [store readHandoffWithError:&error];
        KeiraSSRequire([fallback.sourceURL.path isEqualToString:@"/tmp/legacy.png"],
                       @"alternate handoff fallback was not read");

        NSURL *canonicalURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSData *canonicalData = KeiraSSJSON(
            @"{\"schemaVersion\":1,\"kind\":\"image\",\"sourcePath\":\"/tmp/current.png\",\"scaling\":\"fill\"}"
        );
        KeiraSSRequire([canonicalData writeToURL:canonicalURL atomically:YES],
                       @"could not create canonical handoff fixture");
        store = [[KeiraSSScreenSaverHandoffStore alloc] initWithFileURL:canonicalURL
                                                       fallbackFileURL:fallbackURL];
        KeiraSSScreenSaverHandoff *current = [store readHandoffWithError:&error];
        KeiraSSRequire([current.sourceURL.path isEqualToString:@"/tmp/current.png"],
                       @"stale alternate handoff shadowed the canonical writer");

        NSURL *symlinkURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        KeiraSSRequire([NSFileManager.defaultManager createSymbolicLinkAtURL:symlinkURL
                                                         withDestinationURL:canonicalURL
                                                                      error:&error],
                       @"could not create handoff symlink fixture");
        store = [[KeiraSSScreenSaverHandoffStore alloc] initWithFileURL:symlinkURL];
        error = nil;
        KeiraSSRequire([store readHandoffWithError:&error] == nil,
                       @"a symlinked handoff was unexpectedly accepted");
        KeiraSSRequire(error.code == KeiraSSScreenSaverHandoffErrorInvalidDocument,
                       @"a symlinked handoff returned the wrong error");

        NSURL *oversizedURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSMutableData *oversizedData = [NSMutableData dataWithLength:(64 * 1024) + 1];
        KeiraSSRequire([oversizedData writeToURL:oversizedURL atomically:YES],
                       @"could not create oversized handoff fixture");
        store = [[KeiraSSScreenSaverHandoffStore alloc] initWithFileURL:oversizedURL];
        error = nil;
        KeiraSSRequire([store readHandoffWithError:&error] == nil,
                       @"an oversized handoff was unexpectedly accepted");
        KeiraSSRequire(error.code == KeiraSSScreenSaverHandoffErrorInvalidDocument,
                       @"an oversized handoff returned the wrong error");

        NSURL *mediaDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                            isDirectory:YES];
        KeiraSSRequire([NSFileManager.defaultManager createDirectoryAtURL:mediaDirectory
                                               withIntermediateDirectories:YES
                                                                attributes:nil
                                                                     error:&error],
                       @"could not create media validation fixtures");
        NSURL *invalidVideoURL = [mediaDirectory URLByAppendingPathComponent:@"unsupported.wmv"];
        KeiraSSRequire([[@"not a playable video" dataUsingEncoding:NSUTF8StringEncoding]
            writeToURL:invalidVideoURL atomically:YES],
            @"could not create invalid video fixture");
        KeiraSSRequire(!KeiraSSIsSupportedVideoURL(invalidVideoURL),
                       @"unsupported WMV passed the supported-container gate");
        NSURL *invalidMP4URL = [mediaDirectory URLByAppendingPathComponent:@"invalid.mp4"];
        KeiraSSRequire([[ @"not actually media" dataUsingEncoding:NSUTF8StringEncoding]
            writeToURL:invalidMP4URL atomically:YES],
            @"could not create supported-container fixture");
        KeiraSSRequire(KeiraSSIsSupportedVideoURL(invalidMP4URL),
                       @"the video gate synchronously rejected a supported container suffix");

        NSData *pngData = [[NSData alloc] initWithBase64EncodedString:
            @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            options:0];
        NSURL *previewURL = [mediaDirectory URLByAppendingPathComponent:@"preview.png"];
        KeiraSSRequire([pngData writeToURL:previewURL atomically:YES],
                       @"could not create preview image fixture");
        KeiraSSRequire(KeiraSSIsDecodableImageURL(previewURL),
                       @"valid preview image was not accepted");
        NSURL *previewSymlinkURL = [mediaDirectory URLByAppendingPathComponent:@"preview-link.png"];
        KeiraSSRequire([NSFileManager.defaultManager createSymbolicLinkAtURL:previewSymlinkURL
                                                         withDestinationURL:previewURL
                                                                      error:&error],
                       @"could not create preview symlink fixture");
        KeiraSSRequire(!KeiraSSIsDecodableImageURL(previewSymlinkURL),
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
