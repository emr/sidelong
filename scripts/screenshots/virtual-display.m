// Creates a virtual "XENEON EDGE" in portrait (540x1920 points, 2x) for as long as it runs, so the app can be
// photographed on a Mac without the monitor. Uses CoreGraphics' private virtual display classes; not part of the app.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(strong) dispatch_queue_t queue;
@property(strong) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(strong) NSArray *modes;
@property unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
@property(readonly) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

/// macOS may start the display at 1x, which draws the app at half its size. Picks the 540x1920 mode with 2x pixels.
static BOOL use2x(CGDirectDisplayID display) {
    NSDictionary *all = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes : @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)all));
    for (id m in modes) {
        CGDisplayModeRef mode = (__bridge CGDisplayModeRef)m;
        fprintf(stderr, "mode: %zux%zu points, %zux%zu pixels\n", CGDisplayModeGetWidth(mode), CGDisplayModeGetHeight(mode),
                CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode));
        if (CGDisplayModeGetWidth(mode) == 540 && CGDisplayModeGetPixelWidth(mode) == 1080)
            return CGDisplaySetDisplayMode(display, mode, NULL) == kCGErrorSuccess;
    }
    return NO;
}

int main(void) {
    @autoreleasepool {
        CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        d.queue = dispatch_get_main_queue();
        d.name = @"XENEON EDGE";
        d.maxPixelsWide = 1080;
        d.maxPixelsHigh = 3840;
        d.sizeInMillimeters = CGSizeMake(100, 356);
        d.vendorID = 0x1234;
        d.productID = 0x5678;
        d.serialNum = 1;
        CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
        CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        s.hiDPI = 1;
        Class Mode = NSClassFromString(@"CGVirtualDisplayMode");
        s.modes = @[ [[Mode alloc] initWithWidth:1080 height:3840 refreshRate:60],
                     [[Mode alloc] initWithWidth:540 height:1920 refreshRate:60] ];
        if (!display || ![display applySettings:s]) {
            fprintf(stderr, "could not create the virtual display\n");
            return 1;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!use2x(display.displayID)) {
                fprintf(stderr, "the virtual display has no 2x mode\n");
                exit(1);
            }
            printf("%u\n", display.displayID);
            fflush(stdout);
        });
        dispatch_main();
    }
}
