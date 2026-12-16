#import "KEIRAScreenSaverMediaValidation.h"

#import <ImageIO/ImageIO.h>

BOOL KEIRASSIsSafeRegularFileURL(NSURL *url) {
    if (!url.isFileURL || !url.path.isAbsolutePath) {
        return NO;
    }
    NSNumber *regularFile = nil;
    NSNumber *symbolicLink = nil;
    NSError *error = nil;
    return [url getResourceValue:&regularFile forKey:NSURLIsRegularFileKey error:&error]
        && [url getResourceValue:&symbolicLink forKey:NSURLIsSymbolicLinkKey error:&error]
        && regularFile.boolValue
        && !symbolicLink.boolValue;
}

BOOL KEIRASSIsDecodableImageURL(NSURL *url) {
    if (!KEIRASSIsSafeRegularFileURL(url)) {
        return NO;
    }
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceShouldCache: @NO,
    };
    CGImageSourceRef source = CGImageSourceCreateWithURL(
        (__bridge CFURLRef)url,
        (__bridge CFDictionaryRef)options
    );
    if (source == NULL || CGImageSourceGetCount(source) == 0) {
        if (source != NULL) {
            CFRelease(source);
        }
        return NO;
    }
    NSDictionary *thumbnailOptions = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @64,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(
        source,
        0,
        (__bridge CFDictionaryRef)thumbnailOptions
    );
    BOOL decodable = image != NULL && CGImageGetWidth(image) > 0 && CGImageGetHeight(image) > 0;
    if (image != NULL) {
        CGImageRelease(image);
    }
    CFRelease(source);
    return decodable;
}

BOOL KEIRASSIsSupportedVideoURL(NSURL *url) {
    if (!KEIRASSIsSafeRegularFileURL(url)) {
        return NO;
    }
    static NSSet<NSString *> *supportedExtensions;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        supportedExtensions = [NSSet setWithArray:@[@"m4v", @"mov", @"mp4"]];
    });
    if (![supportedExtensions containsObject:url.pathExtension.lowercaseString]) {
        return NO;
    }

    return YES;
}
