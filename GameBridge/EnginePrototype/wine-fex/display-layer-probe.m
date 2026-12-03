/* Build with clang -framework AppKit -framework QuartzCore. Pass the packaged winemac.so. */
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>

@interface NSView (WineLayerProbe)
- (void)addCALayerHostViewWithContextId:(unsigned int)context;
- (void)updateChildLayerWithContextId:(unsigned int)context rect:(CGRect)rect;
- (void)removeCALayerHostView:(unsigned int)context;
@end

@interface NSWindow (WinePlacementProbe)
- (void)setCanRelocate:(BOOL)canRelocate;
- (NSRect)recoveredFrame:(NSRect)frame contentRect:(NSRect)contentRect
              win32Rect:(CGRect)win32Rect displayChanged:(BOOL)displayChanged;
@end

@interface ProbeWindow : NSWindow
@property CGFloat probeScale;
- (void)windowDidDrawContent;
@end

@implementation ProbeWindow
- (CGFloat)backingScaleFactor { return self.probeScale ?: 1.0; }
- (void)windowDidDrawContent {}
@end

static BOOL check_layer(const char *stage, CALayer *layer, CGRect frame, CGFloat scale)
{
    BOOL passed = layer && CGRectEqualToRect(layer.frame, frame) && layer.contentsScale == scale;
    printf("%s %s frame=(%.0f,%.0f %.0fx%.0f) scale=%.0f\n", stage, passed ? "PASS" : "FAIL",
           layer.frame.origin.x, layer.frame.origin.y,
           layer.frame.size.width, layer.frame.size.height, layer.contentsScale);
    return passed;
}

static BOOL check_display_recovery(void)
{
    NSScreen *screen = NSScreen.screens.firstObject;
    NSRect work = screen.visibleFrame;
    if (NSIsEmptyRect(work)) return NO;
    NSWindow *window = [[NSClassFromString(@"WineWindow") alloc] initWithContentRect:work
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    if (!window) return NO;
    [window setCanRelocate:YES];

    NSRect fullscreen = screen.frame;
    NSRect oversized = NSInsetRect(fullscreen, -100, -100);
    CGRect raw = CGRectMake(0, 100, NSWidth(oversized), NSHeight(oversized));
    NSRect unchanged = [window recoveredFrame:oversized contentRect:oversized win32Rect:raw displayChanged:NO];
    NSRect fitted = [window recoveredFrame:oversized contentRect:oversized win32Rect:raw displayChanged:YES];
    CGRect fullscreenRaw = CGRectMake(0, 0, NSWidth(fullscreen), NSHeight(fullscreen));
    NSRect kept = [window recoveredFrame:fullscreen contentRect:fullscreen win32Rect:fullscreenRaw displayChanged:YES];
    BOOL passed = NSEqualRects(unchanged, oversized) && NSEqualRects(fitted, work) && NSEqualRects(kept, fullscreen);
    printf("oversized on display reconfiguration %s\n", passed ? "PASS" : "FAIL");
    NSRect stranded = NSMakeRect(NSMaxX(fullscreen) + 200, NSMinY(work), 300, 650);
    CGRect strandedRaw = CGRectMake(NSMinX(stranded), 100, 300, 650);
    NSRect recovered = [window recoveredFrame:stranded contentRect:stranded win32Rect:strandedRaw displayChanged:NO];
    BOOL offscreen_passed = NSContainsRect(work, recovered) && NSEqualSizes(stranded.size, recovered.size);
    printf("stranded window fits live visible frame %s\n", offscreen_passed ? "PASS" : "FAIL");
    return passed && offscreen_passed;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool
    {
        if (argc != 2) return 2;
        if (!dlopen(argv[1], RTLD_LAZY | RTLD_LOCAL))
        {
            fprintf(stderr, "%s\n", dlerror());
            return 2;
        }

        [NSApplication sharedApplication];
        ProbeWindow *window = [[ProbeWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 300)
            styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
        window.probeScale = 1;
        NSView *view = [[NSClassFromString(@"WineContentView") alloc] initWithFrame:window.contentView.bounds];
        if (!view) return 2;
        window.contentView = view;
        view.layer.geometryFlipped = NO;

        [view addCALayerHostViewWithContextId:1];
        [view updateChildLayerWithContextId:2 rect:CGRectMake(24, 32, 120, 80)];
        CALayer *top = view.layer.sublayers.firstObject;
        CALayer *child = view.layer.sublayers.lastObject;
        BOOL passed = check_layer("initial top-level", top, CGRectMake(0, 0, 400, 300), 1);
        passed &= check_layer("initial child", child, CGRectMake(24, 188, 120, 80), 1);

        [window setContentSize:NSMakeSize(500, 380)];
        CGFloat resizedY = view.layer.geometryFlipped ? 32 : 268;
        passed &= check_layer("resized top-level", top, CGRectMake(0, 0, 500, 380), 1);
        passed &= check_layer("resized parent, same child rect", child, CGRectMake(24, resizedY, 120, 80), 1);

        view.layer.geometryFlipped = NO;
        window.probeScale = 2;
        [view viewDidChangeBackingProperties];
        passed &= check_layer("2x top-level", top, CGRectMake(0, 0, 500, 380), 2);
        passed &= check_layer("2x child", child, CGRectMake(24, 268, 120, 80), 2);

        window.probeScale = 1;
        [view viewDidChangeBackingProperties];
        passed &= check_layer("1x top-level", top, CGRectMake(0, 0, 500, 380), 1);
        passed &= check_layer("1x child", child, CGRectMake(24, 268, 120, 80), 1);
        [view removeCALayerHostView:1];
        [view removeCALayerHostView:2];
        passed &= view.layer.sublayers.count == 0;
        passed &= check_display_recovery();
        return passed ? 0 : 1;
    }
}
