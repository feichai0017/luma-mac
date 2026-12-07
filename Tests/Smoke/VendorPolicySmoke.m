#import <AppKit/AppKit.h>
#import "VendorPolicy.h"
int main(void) {
    @autoreleasepool {
        NSString *sig = [[NSMutableData dataWithLength:64] base64EncodedStringWithOptions:0];
        NSURL *url = [NSURL URLWithString:@"https://cdn.example.invalid/update.zip"];
        NSCAssert(LumaAcceptsRelease(url,@"application",sig,@"2.9",@"2.10"), @"upgrade rejected");
        NSCAssert(!LumaAcceptsRelease(url,@"application",sig,@"3",@"2"), @"downgrade accepted");
        NSCAssert(!LumaAcceptsRelease(url,@"application",sig,@"2",@"2"), @"same build accepted");
        NSCAssert(!LumaAcceptsRelease(url,@"application",@"invalid",@"1",@"2"), @"unsigned archive");
        NSCAssert(!LumaAcceptsRelease(url,@"package",sig,@"1",@"2"), @"package accepted");
        for (NSString *href in @[@"http://example.invalid/update.zip", @"https://user@example.invalid/update.zip", @"https://example.invalid:123/update.zip", @"file:///tmp/update.zip"]) {
            NSCAssert(!LumaAcceptsRelease([NSURL URLWithString:href],@"application",sig,@"1",@"2"), @"invalid source accepted");
        }
        puts("PASS: package type, signed enclosure, source restrictions and version ordering");
    }
    return 0;
}
