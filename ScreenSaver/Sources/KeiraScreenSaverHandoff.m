#import "KeiraScreenSaverHandoff.h"

NSString *const KeiraSSScreenSaverHandoffErrorDomain = @"com.keiraengine.keira.screensaver.handoff";

static const NSInteger KeiraSSCurrentSchemaVersion = 1;
static const unsigned long long KeiraSSMaximumHandoffBytes = 64 * 1024;

static NSError *KeiraSSError(KeiraSSScreenSaverHandoffError code, NSString *description) {
    return [NSError errorWithDomain:KeiraSSScreenSaverHandoffErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static BOOL KeiraSSIsJSONNumber(id value) {
    if (![value isKindOfClass:NSNumber.class]) {
        return NO;
    }
    return CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}

@interface KeiraSSScreenSaverHandoff ()

@property(nonatomic, readwrite) KeiraSSWallpaperKind kind;
@property(nonatomic, copy, readwrite) NSURL *sourceURL;
@property(nonatomic, copy, nullable, readwrite) NSURL *fallbackSourceURL;
@property(nonatomic, copy, readwrite) NSString *scaling;

@end

@implementation KeiraSSScreenSaverHandoff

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
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
                               @"The screen saver handoff must be a JSON object.");
        }
        return nil;
    }

    NSDictionary *document = value;
    id schemaValue = document[@"schemaVersion"];
    if (!KeiraSSIsJSONNumber(schemaValue)) {
        if (error != NULL) {
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
                               @"The screen saver handoff has no numeric schemaVersion.");
        }
        return nil;
    }
    NSInteger schemaVersion = [schemaValue integerValue];
    if ([schemaValue doubleValue] != (double)schemaVersion) {
        if (error != NULL) {
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
                               @"schemaVersion must be an integer.");
        }
        return nil;
    }
    if (schemaVersion < 1 || schemaVersion > KeiraSSCurrentSchemaVersion) {
        if (error != NULL) {
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorUnsupportedSchema,
                               [NSString stringWithFormat:@"Unsupported screen saver handoff schema %ld.",
                                                          (long)schemaVersion]);
        }
        return nil;
    }

    NSString *kindValue = [document[@"kind"] isKindOfClass:NSString.class]
        ? document[@"kind"]
        : nil;
    KeiraSSWallpaperKind kind;
    if ([kindValue isEqualToString:@"image"]) {
        kind = KeiraSSWallpaperKindImage;
    } else if ([kindValue isEqualToString:@"video"]) {
        kind = KeiraSSWallpaperKindVideo;
    } else {
        if (error != NULL) {
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
                               @"Only image and video handoffs are supported.");
        }
        return nil;
    }

    NSString *sourcePath = [document[@"sourcePath"] isKindOfClass:NSString.class]
        ? document[@"sourcePath"]
        : nil;
    if (sourcePath.length == 0 || !sourcePath.isAbsolutePath) {
        if (error != NULL) {
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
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
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
                               @"fallbackSourcePath must be an absolute image path when present.");
        }
        return nil;
    }
    if (fallbackSourcePath != nil
        && (fallbackSourcePath.length == 0 || !fallbackSourcePath.isAbsolutePath
            || kind != KeiraSSWallpaperKindVideo)) {
        if (error != NULL) {
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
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
            *error = KeiraSSError(KeiraSSScreenSaverHandoffErrorInvalidDocument,
                               @"scaling must be fill, fit, stretch, or center.");
        }
        return nil;
    }

    KeiraSSScreenSaverHandoff *handoff = [[self alloc] init];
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

@implementation KeiraSSScreenSaverHandoffStore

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
    return [self initWithFileURL:KeiraSSScreenSaverHandoffStore.defaultFileURL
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

- (nullable KeiraSSScreenSaverHandoff *)readHandoffWithError:(NSError * _Nullable * _Nullable)error {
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
        || fileSize.unsignedLongLongValue > KeiraSSMaximumHandoffBytes) {
        if (error != NULL) {
            *error = metadataError ?: KeiraSSError(
                KeiraSSScreenSaverHandoffErrorInvalidDocument,
                @"The screen saver handoff must be a small, non-symlinked regular file."
            );
        }
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:sourceURL options:NSDataReadingMappedIfSafe error:error];
    if (data == nil) {
        return nil;
    }
    return [KeiraSSScreenSaverHandoff handoffFromData:data error:error];
}

@end
