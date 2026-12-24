// For CI only, never part of the app. GitHub's Macs have an ordinary screen, and some mistakes in window sizes show
// only on a Retina one. This makes a virtual Retina screen of 1470 x 956 points, made the main one, for as long as this runs.
#import <AppKit/AppKit.h>
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(retain, nonatomic) NSArray *modes;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) dispatch_queue_t queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property(nonatomic) CGSize sizeInMillimeters;
@property(copy, nonatomic) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly, nonatomic) unsigned int displayID;
@end
int main(void) {
  @autoreleasepool {
    CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
    d.queue = dispatch_get_main_queue(); d.name = @"Retina test"; d.maxPixelsWide = 2940; d.maxPixelsHigh = 1912;
    d.sizeInMillimeters = CGSizeMake(290, 189); d.productID = 0x1234; d.vendorID = 0x3456; d.serialNum = 1;
    CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
    s.hiDPI = 1;
    s.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1470 height:956 refreshRate:60]];
    BOOL ok = [v applySettings:s];
    sleep(2);
    CGDisplayConfigRef c; CGBeginDisplayConfiguration(&c);
    CGConfigureDisplayOrigin(c, CGMainDisplayID() == v.displayID ? 0 : CGMainDisplayID(), 1470, 0);
    CGConfigureDisplayOrigin(c, v.displayID, 0, 0);
    CGError e = CGCompleteDisplayConfiguration(c, kCGConfigureForSession);
    sleep(1);
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(v.displayID);
    printf("virtual %u ok=%d move=%d main=%u points=%zux%zu pixels=%zux%zu\n", v.displayID, ok, e, CGMainDisplayID(), CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m), CGDisplayModeGetPixelWidth(m), CGDisplayModeGetPixelHeight(m));
    fflush(stdout);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1200]];
  }
}
