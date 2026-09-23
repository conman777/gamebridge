#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdlib.h>

/* Read only metadata of windows owned by an already verified CS2 PID. */
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        char *end;
        long pid = strtol(argv[1], &end, 10);
        if (!*argv[1] || *end || pid <= 0 || pid > INT_MAX) return 2;
        NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
            kCGWindowListOptionAll, kCGNullWindowID));
        NSMutableArray *matches = [NSMutableArray array];
        for (NSDictionary *window in windows) {
            if ([window[(id)kCGWindowOwnerPID] intValue] != pid) continue;
            [matches addObject:@{
                @"window_id": window[(id)kCGWindowNumber],
                @"layer": window[(id)kCGWindowLayer],
                @"bounds": window[(id)kCGWindowBounds],
                @"alpha": window[(id)kCGWindowAlpha]
            }];
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:matches options:0 error:nil];
        fwrite(data.bytes, 1, data.length, stdout);
        puts("");
        return matches.count ? 0 : 1;
    }
}
