#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <ScreenSaver/ScreenSaver.h>

#import "KEIRAScreenSaverHandoff.h"
#import "KEIRAScreenSaverMediaValidation.h"

static void *KEIRASSPlayerItemStatusContext = &KEIRASSPlayerItemStatusContext;
static void *KEIRASSPlayerCurrentItemContext = &KEIRASSPlayerCurrentItemContext;
static void *KEIRASSPlayerLayerReadyContext = &KEIRASSPlayerLayerReadyContext;
static const NSTimeInterval KEIRASSVideoReadinessTimeout = 8.0;

@interface KEIRAScreenSaverView : ScreenSaverView

@property(nonatomic, strong, nullable) CALayer *wallpaperLayer;
@property(nonatomic, strong, nullable) AVQueuePlayer *queuePlayer;
@property(nonatomic, strong, nullable) AVPlayerLooper *playerLooper;
@property(nonatomic, strong, nullable) AVPlayerLayer *videoLayer;
@property(nonatomic, strong, nullable) CALayer *videoFallbackLayer;
@property(nonatomic, strong, nullable) AVPlayerItem *observedPlayerItem;
@property(nonatomic, strong, nullable) id failedToPlayObserver;
@property(nonatomic, copy, nullable) NSURL *videoFallbackSourceURL;
@property(nonatomic, copy, nullable) NSString *videoFallbackScaling;
@property(nonatomic, copy, nullable) dispatch_block_t videoReadinessDeadline;
@property(nonatomic) BOOL observingPlayerCurrentItem;
@property(nonatomic) BOOL observingPlayerItemStatus;
@property(nonatomic) BOOL observingVideoLayerReady;
@property(nonatomic) NSUInteger videoObservationGeneration;

@end

@implementation KEIRAScreenSaverView

- (nullable instancetype)initWithFrame:(NSRect)frame isPreview:(BOOL)isPreview {
    self = [super initWithFrame:frame isPreview:isPreview];
    if (self != nil) {
        self.animationTimeInterval = 1.0;
        self.wantsLayer = YES;
        self.layer.backgroundColor = NSColor.blackColor.CGColor;
    }
    return self;
}

- (nullable instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self != nil) {
        self.animationTimeInterval = 1.0;
        self.wantsLayer = YES;
        self.layer.backgroundColor = NSColor.blackColor.CGColor;
    }
    return self;
}

- (void)startAnimation {
    [super startAnimation];
    [self loadCurrentWallpaper];
    [self.queuePlayer play];
}

- (void)stopAnimation {
    [self releasePlaybackResources];
    [super stopAnimation];
}

- (void)animateOneFrame {
    // Images are static and AVPlayerLayer drives video presentation. A one-second
    // no-op timer keeps ScreenSaverView's lifecycle intact without a 60 Hz wakeup.
}

- (void)layout {
    [super layout];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.wallpaperLayer.frame = self.bounds;
    self.wallpaperLayer.contentsScale = self.window.backingScaleFactor ?: 2.0;
    self.videoFallbackLayer.frame = self.bounds;
    self.videoFallbackLayer.contentsScale = self.window.backingScaleFactor ?: 2.0;
    [CATransaction commit];
}

- (void)loadCurrentWallpaper {
    [self releasePlaybackResources];

    NSError *error = nil;
    KEIRASSScreenSaverHandoff *handoff = [[[KEIRASSScreenSaverHandoffStore alloc] init]
        readHandoffWithError:&error];
    if (handoff == nil) {
        return;
    }

    if (!KEIRASSIsSafeRegularFileURL(handoff.sourceURL)) {
        return;
    }

    switch (handoff.kind) {
    case KEIRASSWallpaperKindImage:
        [self installImageAtURL:handoff.sourceURL scaling:handoff.scaling];
        break;
    case KEIRASSWallpaperKindVideo:
        [self installVideoAtURL:handoff.sourceURL
                       scaling:handoff.scaling
               fallbackImageURL:handoff.fallbackSourceURL];
        break;
    }
}

- (void)installImageAtURL:(NSURL *)url scaling:(NSString *)scaling {
    CALayer *layer = [self imageLayerAtURL:url scaling:scaling];
    if (layer != nil) {
        [self installWallpaperLayer:layer];
    }
}

- (nullable CALayer *)imageLayerAtURL:(NSURL *)url scaling:(NSString *)scaling {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (source == NULL) {
        return nil;
    }

    CGFloat backingScale = self.window.backingScaleFactor ?: 2.0;
    CGFloat longestSide = MAX(NSWidth(self.bounds), NSHeight(self.bounds));
    size_t maximumPixelSize = (size_t)MAX(1.0, ceil(longestSide * backingScale));
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(maximumPixelSize),
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (image == NULL) {
        return nil;
    }

    CALayer *layer = [CALayer layer];
    layer.contents = (__bridge id)image;
    layer.contentsGravity = [self contentsGravityForScaling:scaling];
    layer.contentsScale = backingScale;
    layer.magnificationFilter = kCAFilterLinear;
    layer.minificationFilter = kCAFilterTrilinear;
    CGImageRelease(image);
    return layer;
}

- (void)installVideoAtURL:(NSURL *)url
                  scaling:(NSString *)scaling
          fallbackImageURL:(nullable NSURL *)fallbackImageURL {
    NSURL *validatedFallbackURL = fallbackImageURL != nil
        && KEIRASSIsDecodableImageURL(fallbackImageURL)
        ? fallbackImageURL
        : nil;
    if (!KEIRASSIsSupportedVideoURL(url)) {
        if (validatedFallbackURL != nil) {
            [self installImageAtURL:validatedFallbackURL scaling:scaling];
        }
        return;
    }

    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    AVQueuePlayer *player = [AVQueuePlayer queuePlayerWithItems:@[]];
    player.muted = YES;
    player.allowsExternalPlayback = NO;
    player.preventsDisplaySleepDuringVideoPlayback = NO;
    player.automaticallyWaitsToMinimizeStalling = NO;

    AVPlayerLooper *looper = [AVPlayerLooper playerLooperWithPlayer:player templateItem:item];
    AVPlayerLayer *layer = [AVPlayerLayer playerLayerWithPlayer:player];
    layer.videoGravity = [self videoGravityForScaling:scaling];

    self.queuePlayer = player;
    self.playerLooper = looper;
    self.videoLayer = layer;
    self.videoFallbackSourceURL = validatedFallbackURL;
    self.videoFallbackScaling = scaling;
    [self installWallpaperLayer:layer];
    if (validatedFallbackURL != nil) {
        CALayer *fallbackLayer = [self imageLayerAtURL:validatedFallbackURL scaling:scaling];
        if (fallbackLayer != nil) {
            fallbackLayer.frame = self.bounds;
            [self.layer addSublayer:fallbackLayer];
            self.videoFallbackLayer = fallbackLayer;
        }
    }

    self.observingPlayerCurrentItem = YES;
    [player addObserver:self
             forKeyPath:@"currentItem"
                options:NSKeyValueObservingOptionNew
                context:KEIRASSPlayerCurrentItemContext];
    [self rebindCurrentVideoItemObservers];
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context == KEIRASSPlayerItemStatusContext) {
        AVPlayerItem *item = [object isKindOfClass:AVPlayerItem.class] ? object : nil;
        if (item.status == AVPlayerItemStatusFailed) {
            NSUInteger generation = self.videoObservationGeneration;
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation == weakSelf.videoObservationGeneration
                    && item == weakSelf.observedPlayerItem) {
                    [weakSelf showVideoFallbackAfterFailure];
                }
            });
        }
        return;
    }
    if (context == KEIRASSPlayerCurrentItemContext) {
        AVQueuePlayer *player = [object isKindOfClass:AVQueuePlayer.class] ? object : nil;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (player == weakSelf.queuePlayer) {
                [weakSelf rebindCurrentVideoItemObservers];
            }
        });
        return;
    }
    if (context == KEIRASSPlayerLayerReadyContext) {
        AVPlayerLayer *layer = [object isKindOfClass:AVPlayerLayer.class] ? object : nil;
        if (layer.readyForDisplay) {
            NSUInteger generation = self.videoObservationGeneration;
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation == weakSelf.videoObservationGeneration
                    && layer == weakSelf.videoLayer && layer.readyForDisplay) {
                    [weakSelf cancelVideoReadinessDeadline];
                    weakSelf.videoFallbackLayer.hidden = YES;
                }
            });
        }
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)rebindCurrentVideoItemObservers {
    self.videoObservationGeneration += 1;
    NSUInteger generation = self.videoObservationGeneration;
    [self stopObservingCurrentVideoItem];
    self.videoFallbackLayer.hidden = NO;

    AVPlayerItem *item = self.queuePlayer.currentItem;
    if (item == nil) {
        return;
    }
    self.observedPlayerItem = item;
    self.observingPlayerItemStatus = YES;
    [item addObserver:self
           forKeyPath:@"status"
              options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
              context:KEIRASSPlayerItemStatusContext];

    if (self.videoLayer != nil) {
        self.observingVideoLayerReady = YES;
        [self.videoLayer addObserver:self
                          forKeyPath:@"readyForDisplay"
                             options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                             context:KEIRASSPlayerLayerReadyContext];
    }

    __weak typeof(self) weakSelf = self;
    self.failedToPlayObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:AVPlayerItemFailedToPlayToEndTimeNotification
                    object:item
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) {
                    (void)notification;
                    if (generation == weakSelf.videoObservationGeneration
                        && item == weakSelf.observedPlayerItem) {
                        [weakSelf showVideoFallbackAfterFailure];
                    }
                }];
    [self armVideoReadinessDeadlineForGeneration:generation item:item];
}

- (void)armVideoReadinessDeadlineForGeneration:(NSUInteger)generation
                                           item:(AVPlayerItem *)item {
    [self cancelVideoReadinessDeadline];
    // With no validated still there is nothing safer to reveal; retain the
    // decoder so an unusually slow asset can still recover. Normal video
    // handoffs include Keira's bounded full-resolution representative.
    if (self.videoFallbackSourceURL == nil) {
        return;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_block_t deadline = dispatch_block_create(0, ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf == nil
            || generation != strongSelf.videoObservationGeneration
            || item != strongSelf.observedPlayerItem
            || strongSelf.videoLayer.readyForDisplay) {
            return;
        }
        [strongSelf showVideoFallbackAfterFailure];
    });
    self.videoReadinessDeadline = deadline;
    dispatch_after(
        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(KEIRASSVideoReadinessTimeout * (NSTimeInterval)NSEC_PER_SEC)
        ),
        dispatch_get_main_queue(),
        deadline
    );
}

- (void)cancelVideoReadinessDeadline {
    if (self.videoReadinessDeadline != nil) {
        dispatch_block_cancel(self.videoReadinessDeadline);
        self.videoReadinessDeadline = nil;
    }
}

- (void)stopObservingCurrentVideoItem {
    [self cancelVideoReadinessDeadline];
    if (self.observingPlayerItemStatus && self.observedPlayerItem != nil) {
        [self.observedPlayerItem removeObserver:self
                                     forKeyPath:@"status"
                                        context:KEIRASSPlayerItemStatusContext];
    }
    self.observingPlayerItemStatus = NO;
    self.observedPlayerItem = nil;
    if (self.observingVideoLayerReady && self.videoLayer != nil) {
        [self.videoLayer removeObserver:self
                             forKeyPath:@"readyForDisplay"
                                context:KEIRASSPlayerLayerReadyContext];
    }
    self.observingVideoLayerReady = NO;
    if (self.failedToPlayObserver != nil) {
        [NSNotificationCenter.defaultCenter removeObserver:self.failedToPlayObserver];
        self.failedToPlayObserver = nil;
    }
}

- (void)showVideoFallbackAfterFailure {
    NSURL *fallbackURL = self.videoFallbackSourceURL;
    NSString *scaling = self.videoFallbackScaling;
    [self releasePlaybackResources];
    if (fallbackURL != nil && scaling != nil && KEIRASSIsDecodableImageURL(fallbackURL)) {
        [self installImageAtURL:fallbackURL scaling:scaling];
    }
}

- (void)installWallpaperLayer:(CALayer *)layer {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.frame = self.bounds;
    [self.layer addSublayer:layer];
    self.wallpaperLayer = layer;
    [CATransaction commit];
}

- (void)releasePlaybackResources {
    self.videoObservationGeneration += 1;
    if (self.observingPlayerCurrentItem && self.queuePlayer != nil) {
        [self.queuePlayer removeObserver:self
                              forKeyPath:@"currentItem"
                                 context:KEIRASSPlayerCurrentItemContext];
    }
    self.observingPlayerCurrentItem = NO;
    [self stopObservingCurrentVideoItem];
    [self.queuePlayer pause];
    [self.playerLooper disableLooping];
    [self.queuePlayer removeAllItems];
    self.videoLayer.player = nil;
    [self.videoFallbackLayer removeFromSuperlayer];
    self.videoFallbackLayer = nil;
    [self.wallpaperLayer removeFromSuperlayer];
    self.wallpaperLayer = nil;
    self.videoLayer = nil;
    self.playerLooper = nil;
    self.queuePlayer = nil;
    self.videoFallbackSourceURL = nil;
    self.videoFallbackScaling = nil;
}

- (CALayerContentsGravity)contentsGravityForScaling:(NSString *)scaling {
    if ([scaling isEqualToString:@"fit"]) {
        return kCAGravityResizeAspect;
    }
    if ([scaling isEqualToString:@"stretch"]) {
        return kCAGravityResize;
    }
    if ([scaling isEqualToString:@"center"]) {
        return kCAGravityCenter;
    }
    return kCAGravityResizeAspectFill;
}

- (AVLayerVideoGravity)videoGravityForScaling:(NSString *)scaling {
    if ([scaling isEqualToString:@"fit"] || [scaling isEqualToString:@"center"]) {
        return AVLayerVideoGravityResizeAspect;
    }
    if ([scaling isEqualToString:@"stretch"]) {
        return AVLayerVideoGravityResize;
    }
    return AVLayerVideoGravityResizeAspectFill;
}

@end
