#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <IOSurface/IOSurface.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, const char* argv[]) {
    if (argc != 3) {
        fprintf(stderr, "usage: snapshot_iosurface SURFACE_ID OUTPUT.png\n");
        return 64;
    }
    const uint32_t surfaceID = (uint32_t)strtoul(argv[1], NULL, 10);
    IOSurfaceRef surface = IOSurfaceLookup(surfaceID);
    if (!surface) {
        fprintf(stderr, "IOSurfaceLookup(%u) failed\n", surfaceID);
        return 2;
    }
    const IOReturn lockResult = IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
    if (lockResult != kIOReturnSuccess) {
        fprintf(stderr, "IOSurfaceLock failed: 0x%x\n", lockResult);
        CFRelease(surface);
        return 3;
    }

    const size_t width = IOSurfaceGetWidth(surface);
    const size_t height = IOSurfaceGetHeight(surface);
    const size_t bytesPerRow = IOSurfaceGetBytesPerRow(surface);
    const size_t allocationSize = IOSurfaceGetAllocSize(surface);
    void* base = IOSurfaceGetBaseAddress(surface);
    // An IOSurface read lock does not freeze a Metal producer. Copy the
    // pixels before ImageIO starts encoding, retrying a concurrent update.
    CFDataRef snapshot = NULL;
    if (base && width && height && width <= bytesPerRow / 4 &&
        height <= allocationSize / bytesPerRow && bytesPerRow <= (512u << 20) / height) {
        const size_t size = bytesPerRow * height;
        for (int attempt = 0; attempt < 3; ++attempt) {
            snapshot = CFDataCreate(NULL, base, (CFIndex)size);
            if (!snapshot || memcmp(CFDataGetBytePtr(snapshot), base, size) == 0) break;
            CFRelease(snapshot);
            snapshot = NULL;
        }
    }
    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    CFRelease(surface);
    if (!snapshot) {
        fprintf(stderr, "could not copy a stable IOSurface frame\n");
        return 4;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(snapshot);
    CFRelease(snapshot);
    if (!provider) return 4;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    const CGBitmapInfo bitmapInfo =
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst;
    CGImageRef image = CGImageCreate(
        width,
        height,
        8,
        32,
        bytesPerRow,
        colorSpace,
        bitmapInfo,
        provider,
        NULL,
        false,
        kCGRenderingIntentDefault
    );
    CFURLRef outputURL = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault,
        (const UInt8*)argv[2],
        strlen(argv[2]),
        false
    );
    CGImageDestinationRef destination = outputURL
        ? CGImageDestinationCreateWithURL(outputURL, CFSTR("public.png"), 1, NULL)
        : NULL;
    bool ok = false;
    if (destination && image) {
        CGImageDestinationAddImage(destination, image, NULL);
        ok = CGImageDestinationFinalize(destination);
    }
    if (destination) CFRelease(destination);
    if (outputURL) CFRelease(outputURL);
    if (image) CGImageRelease(image);
    if (colorSpace) CGColorSpaceRelease(colorSpace);
    if (provider) CGDataProviderRelease(provider);
    if (!ok) {
        fprintf(stderr, "failed to write %s\n", argv[2]);
        return 4;
    }
    printf("%zux%zu\n", width, height);
    return 0;
}
