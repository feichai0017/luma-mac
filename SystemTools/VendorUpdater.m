#import <AppKit/AppKit.h>
#import <Security/Security.h>
#import "VendorPolicy.h"

// Sparkle owns the download, EdDSA and code signature verification, user consent, and replacement.
// Only Developer ID apps with a pinned Ed25519 key and the approved bundle-declared feed qualify.
static NSBundle *checkedTarget(NSString *path, NSString *identifier, NSString *build, NSString *feed) {
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
    if (![url.pathExtension.lowercaseString isEqual:@"app"] || ![url.path isEqual:url.URLByResolvingSymlinksInPath.path]) return nil;
    NSArray *roots = @[ @"/Applications", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"] ];
    if (![roots containsObject:url.URLByDeletingLastPathComponent.path]) return nil;
    SecStaticCodeRef code = NULL; SecRequirementRef requirement = NULL;
    OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)url, kSecCSDefaultFlags, &code);
    if (status != errSecSuccess) return nil;
    status = SecRequirementCreateWithString(CFSTR("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"), kSecCSDefaultFlags, &requirement);
    if (status == errSecSuccess) status = SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSCheckAllArchitectures, requirement);
    if (requirement) CFRelease(requirement); CFRelease(code);
    if (status != errSecSuccess) return nil;
    NSBundle *bundle = [NSBundle bundleWithURL:url]; NSDictionary *info = bundle.infoDictionary;
    NSString *key = info[@"SUPublicEDKey"];
    NSURLComponents *parts = [NSURLComponents componentsWithString:feed];
    if (![info[@"CFBundleIdentifier"] isEqual:identifier] || ![info[@"CFBundleVersion"] isEqual:build] ||
        ![info[@"SUFeedURL"] isEqual:feed] || ![parts.scheme isEqual:@"https"] || !parts.host.length || parts.user || parts.password ||
        ![key isKindOfClass:NSString.class] || [[NSData alloc] initWithBase64EncodedString:key options:0].length != 32) return nil;
    return bundle;
}

@interface VendorSession : NSObject <SPUUpdaterDelegate>
@property(nonatomic,strong) SPUUpdater *updater;
@property(nonatomic,copy) NSString *feed;
@property(nonatomic) BOOL probe;
@property(nonatomic,strong) NSBundle *target;
@property(nonatomic,copy) NSString *originalBuild;
@end
@implementation VendorSession
- (NSString *)feedURLStringForUpdater:(SPUUpdater *)updater { return self.feed; }
- (BOOL)updaterShouldPromptForPermissionToCheckForUpdates:(SPUUpdater *)updater { return NO; }
- (BOOL)updater:(SPUUpdater *)updater mayPerformUpdateCheck:(SPUUpdateCheck)check error:(NSError *__autoreleasing *)error {
    return check == (self.probe ? SPUUpdateCheckUpdateInformation : SPUUpdateCheckUpdates);
}
- (BOOL)updater:(SPUUpdater *)updater shouldProceedWithUpdate:(SUAppcastItem *)item updateCheck:(SPUUpdateCheck)check error:(NSError *__autoreleasing *)error {
    NSDictionary *installed = [NSDictionary dictionaryWithContentsOfURL:[self.target.bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *current = installed[@"CFBundleVersion"];
    NSURL *url = item.fileURL;
    NSDictionary *enclosure = item.propertiesDictionary[@"enclosure"];
    NSString *signature = [enclosure isKindOfClass:NSDictionary.class] ? enclosure[@"sparkle:edSignature"] : nil;
    BOOL allowed = [current isEqual:self.originalBuild] && [installed[@"SUFeedURL"] isEqual:self.feed] &&
        LumaAcceptsRelease(url, item.installationType, signature, current, item.versionString);
    if (!allowed && error) *error = [NSError errorWithDomain:@"org.lumaworkbench.VendorUpdater" code:1 userInfo:@{NSLocalizedDescriptionKey:@"此发布物未通过应用包、HTTPS 地址、Ed25519 签名字段或较高构建号核对。请在原厂应用内检查。"}];
    return allowed;
}
- (BOOL)updater:(SPUUpdater *)updater shouldDownloadReleaseNotesForUpdate:(SUAppcastItem *)item { return NO; }
- (void)updater:(SPUUpdater *)updater didFindValidUpdate:(SUAppcastItem *)item {
    if (self.probe) { puts("compatible update available"); exit(0); }
}
- (void)updaterDidNotFindUpdate:(SPUUpdater *)updater error:(NSError *)error {
    if (self.probe) { puts("no compatible update"); exit(0); }
}
- (void)updater:(SPUUpdater *)updater didFinishUpdateCycleForUpdateCheck:(SPUUpdateCheck)check error:(NSError *)error {
    if (check != (self.probe ? SPUUpdateCheckUpdateInformation : SPUUpdateCheckUpdates)) return;
    if (self.probe) puts(error && error.code != SUNoUpdateError ? "probe failed" : "probe complete");
    // Keep native Sparkle diagnostics visible via its standard user interface.
    exit(error && error.code != SUNoUpdateError && error.code != SUInstallationCanceledError ? 1 : 0);
}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        if (args.count == 2 && [args[1] isEqual:@"--version"]) { puts("Luma Vendor Updater / Sparkle 2.10.1"); return 0; }
        if (args.count != 6 || ![@[@"--check-target", @"--probe", @"--update"] containsObject:args[1]]) return 2;
        NSBundle *bundle = checkedTarget(args[2],args[3],args[4],args[5]);
        if (!bundle) return 3;
        if ([args[1] isEqual:@"--check-target"]) return 0;
        BOOL probe = [args[1] isEqual:@"--probe"];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:probe ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular];
        VendorSession *session = [[VendorSession alloc] init]; session.feed = args[5]; session.probe = probe; session.target = bundle; session.originalBuild = args[4];
        SPUStandardUserDriver *driver = [[SPUStandardUserDriver alloc] initWithHostBundle:bundle delegate:nil];
        session.updater = [[SPUUpdater alloc] initWithHostBundle:bundle applicationBundle:bundle userDriver:driver delegate:session];
        NSError *error = nil;
        if (![session.updater startUpdater:&error]) return 4;
        if (probe) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 35 * NSEC_PER_SEC),dispatch_get_main_queue(), ^{ fputs("vendor feed timed out\n",stderr); exit(5); });
            [session.updater checkForUpdateInformation];
        } else {
            [NSApp activateIgnoringOtherApps:YES]; [session.updater checkForUpdates];
        }
        // The updater holds its delegate weakly for the entire interactive session.
        __attribute__((objc_precise_lifetime)) VendorSession *keepAlive = session;
        [NSApp run]; (void)keepAlive;
    }
    return 0;
}
