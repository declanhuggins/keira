#import "KEIRAScreenSaverHandoff.h"

NSString *const KEIRASSScreenSaverHandoffErrorDomain = @"com.keiraengine.keira.screensaver.handoff";

static const NSInteger KEIRASSCurrentSchemaVersion = 1;
static const unsigned long long KEIRASSMaximumHandoffBytes = 64 * 1024;

static NSError *KEIRASSError(KEIRASSScreenSaverHandoffError code, NSString *description) {
    return [NSError errorWithDomain:KEIRASSScreenSaverHandoffErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static BOOL KEIRASSIsJSONNumber(id value) {
    if (![value isKindOfClass:NSNumber.class]) {
        return NO;
    }
    return CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}

@interface KEIRASSScreenSaverHandoff ()

@property(nonatomic, readwrite) KEIRASSWallpaperKind kind;
@property(nonatomic, copy, readwrite) NSURL *sourceURL;
@property(nonatomic, copy, nullable, readwrite) NSURL *fallbackSourceURL;
@property(nonatomic, copy, readwrite) NSString *scaling;

@end

@implementation KEIRASSScreenSaverHandoff

+ (nullable instancetype)handoffFromData:(NSData *)data
                                   error:(NSError * _Nullable * _Nullable)error {
    NSError *jsonError = nil;
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    if (value == nil) {
        if (error != NULL) {
            *error = jsonError;
        }
        return nil;
    }
    if (![value isKindOfClass:NSDictionary.class]) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"The screen saver handoff must be a JSON object.");
        }
        return nil;
    }

    NSDictionary *document = value;
    id schemaValue = document[@"schemaVersion"];
    if (!KEIRASSIsJSONNumber(schemaValue)) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"The screen saver handoff has no numeric schemaVersion.");
        }
        return nil;
    }
    NSInteger schemaVersion = [schemaValue integerValue];
    if ([schemaValue doubleValue] != (double)schemaVersion) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"schemaVersion must be an integer.");
        }
        return nil;
    }
    if (schemaVersion < 1 || schemaVersion > KEIRASSCurrentSchemaVersion) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorUnsupportedSchema,
                               [NSString stringWithFormat:@"Unsupported screen saver handoff schema %ld.",
                                                          (long)schemaVersion]);
        }
        return nil;
    }

    NSString *kindValue = [document[@"kind"] isKindOfClass:NSString.class]
        ? document[@"kind"]
        : nil;
    KEIRASSWallpaperKind kind;
    if ([kindValue isEqualToString:@"image"]) {
        kind = KEIRASSWallpaperKindImage;
    } else if ([kindValue isEqualToString:@"video"]) {
        kind = KEIRASSWallpaperKindVideo;
    } else {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"Only image and video handoffs are supported.");
        }
        return nil;
    }

    NSString *sourcePath = [document[@"sourcePath"] isKindOfClass:NSString.class]
        ? document[@"sourcePath"]
        : nil;
    if (sourcePath.length == 0 || !sourcePath.isAbsolutePath) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"sourcePath must be a nonempty absolute file path.");
        }
        return nil;
    }

    id fallbackSourceValue = document[@"fallbackSourcePath"];
    NSString *fallbackSourcePath = [fallbackSourceValue isKindOfClass:NSString.class]
        ? fallbackSourceValue
        : nil;
    if (fallbackSourceValue != nil && fallbackSourceValue != NSNull.null
        && fallbackSourcePath == nil) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"fallbackSourcePath must be an absolute image path when present.");
        }
        return nil;
    }
    if (fallbackSourcePath != nil
        && (fallbackSourcePath.length == 0 || !fallbackSourcePath.isAbsolutePath
            || kind != KEIRASSWallpaperKindVideo)) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"fallbackSourcePath is supported only as an absolute video fallback path.");
        }
        return nil;
    }

    NSString *scaling = [document[@"scaling"] isKindOfClass:NSString.class]
        ? document[@"scaling"]
        : nil;
    NSSet<NSString *> *validScaling = [NSSet setWithArray:@[@"fill", @"fit", @"stretch", @"center"]];
    if (![validScaling containsObject:scaling]) {
        if (error != NULL) {
            *error = KEIRASSError(KEIRASSScreenSaverHandoffErrorInvalidDocument,
                               @"scaling must be fill, fit, stretch, or center.");
        }
        return nil;
    }

    KEIRASSScreenSaverHandoff *handoff = [[self alloc] init];
    handoff.kind = kind;
    handoff.sourceURL = [NSURL fileURLWithPath:sourcePath isDirectory:NO].standardizedURL;
    if (fallbackSourcePath != nil) {
        handoff.fallbackSourceURL = [NSURL fileURLWithPath:fallbackSourcePath
                                               isDirectory:NO].standardizedURL;
    }
    handoff.scaling = scaling;
    return handoff;
}

@end

@implementation KEIRASSScreenSaverHandoffStore

+ (NSURL *)defaultFileURL {
    NSURL *applicationSupport = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                                     inDomains:NSUserDomainMask].firstObject;
    if (applicationSupport == nil) {
        applicationSupport = NSFileManager.defaultManager.homeDirectoryForCurrentUser;
    }
    NSURL *root = [applicationSupport URLByAppendingPathComponent:@"Keira" isDirectory:YES];
    NSURL *legacy = [applicationSupport URLByAppendingPathComponent:@"KEIRA" isDirectory:YES];
    if (![NSFileManager.defaultManager fileExistsAtPath:root.path] &&
        [NSFileManager.defaultManager fileExistsAtPath:legacy.path]) {
        root = legacy;
    }
    return [[root
        URLByAppendingPathComponent:@"ScreenSaver" isDirectory:YES]
        URLByAppendingPathComponent:@"active-wallpaper.json" isDirectory:NO];
}

- (instancetype)init {
    return [self initWithFileURL:KEIRASSScreenSaverHandoffStore.defaultFileURL
                fallbackFileURL:nil];
}

- (instancetype)initWithFileURL:(NSURL *)fileURL {
    return [self initWithFileURL:fileURL fallbackFileURL:nil];
}

- (instancetype)initWithFileURL:(NSURL *)fileURL fallbackFileURL:(nullable NSURL *)fallbackFileURL {
    self = [super init];
    if (self != nil) {
        _fileURL = [fileURL copy];
        _fallbackFileURL = [fallbackFileURL copy];
    }
    return self;
}

- (nullable KEIRASSScreenSaverHandoff *)readHandoffWithError:(NSError * _Nullable * _Nullable)error {
    NSURL *sourceURL = self.fileURL;
    if (![NSFileManager.defaultManager fileExistsAtPath:sourceURL.path]) {
        sourceURL = self.fallbackFileURL;
    }
    if (sourceURL == nil || ![NSFileManager.defaultManager fileExistsAtPath:sourceURL.path]) {
        return nil;
    }
    NSNumber *regularFile = nil;
    NSNumber *symbolicLink = nil;
    NSNumber *fileSize = nil;
    NSError *metadataError = nil;
    BOOL readMetadata = [sourceURL getResourceValue:&regularFile
                                             forKey:NSURLIsRegularFileKey
                                              error:&metadataError]
        && [sourceURL getResourceValue:&symbolicLink
                                forKey:NSURLIsSymbolicLinkKey
                                 error:&metadataError]
        && [sourceURL getResourceValue:&fileSize
                                forKey:NSURLFileSizeKey
                                 error:&metadataError];
    if (!readMetadata || !regularFile.boolValue || symbolicLink.boolValue
        || fileSize.unsignedLongLongValue > KEIRASSMaximumHandoffBytes) {
        if (error != NULL) {
            *error = metadataError ?: KEIRASSError(
                KEIRASSScreenSaverHandoffErrorInvalidDocument,
                @"The screen saver handoff must be a small, non-symlinked regular file."
            );
        }
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:sourceURL options:NSDataReadingMappedIfSafe error:error];
    if (data == nil) {
        return nil;
    }
    return [KEIRASSScreenSaverHandoff handoffFromData:data error:error];
}

@end
