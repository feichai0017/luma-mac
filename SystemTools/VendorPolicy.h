#import <Sparkle/Sparkle.h>

static BOOL LumaAcceptsRelease(NSURL *url, NSString *kind, NSString *signature, NSString *current, NSString *candidate) {
    if (![signature isKindOfClass:NSString.class] || [[NSData alloc] initWithBase64EncodedString:signature options:0].length != 64) return NO;
    return [url.scheme.lowercaseString isEqual:@"https"] && url.host.length && !url.user && !url.password && (!url.port || url.port.integerValue == 443) &&
        [kind isEqual:@"application"] && current.length && candidate.length &&
        [SUStandardVersionComparator.defaultComparator compareVersion:candidate toVersion:current] == NSOrderedDescending;
}
