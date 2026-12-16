#import <Foundation/Foundation.h>
#import <ScreenSaver/ScreenSaver.h>

static void KEIRASSFail(NSString *message) {
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    exit(1);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) {
            KEIRASSFail(@"expected the .saver bundle path");
        }
        NSString *path = [NSString stringWithUTF8String:argv[1]];
        NSBundle *bundle = [NSBundle bundleWithPath:path];
        if (bundle == nil) {
            KEIRASSFail(@"could not create NSBundle");
        }
        NSError *error = nil;
        if (![bundle loadAndReturnError:&error]) {
            KEIRASSFail(error.localizedDescription ?: @"could not load bundle");
        }
        Class principalClass = bundle.principalClass;
        if (principalClass == Nil || ![principalClass isSubclassOfClass:ScreenSaverView.class]) {
            KEIRASSFail(@"NSPrincipalClass is not a ScreenSaverView subclass");
        }
        ScreenSaverView *view = [[principalClass alloc]
            initWithFrame:NSMakeRect(0, 0, 320, 180)
            isPreview:YES];
        if (view == nil) {
            KEIRASSFail(@"principal screen saver view could not be initialized");
        }
        puts("BundleLoadTests: passed");
    }
    return 0;
}
