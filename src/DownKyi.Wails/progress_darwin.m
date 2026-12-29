#import <Cocoa/Cocoa.h>

// NSDockTile doesn't redraw its content view automatically. Keep the original
// app icon at its native scale and draw just the small progress capsule.
@interface DKDownloadTile : NSView
@property(nonatomic) NSInteger mode;
@property(nonatomic) NSInteger percent;
@end

@implementation DKDownloadTile
- (void)drawRect:(NSRect)dirtyRect {
    NSRect bounds = self.bounds;
    [NSApp.applicationIconImage drawInRect:bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    // Grow toward the bottom edge, leaving the K clear at small Dock sizes.
    NSRect track = NSMakeRect(w * .14, h * .055, w * .72, h * .12);
    CGFloat radius = NSHeight(track) / 2;
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:track xRadius:radius yRadius:radius];
    [[NSColor colorWithWhite:0 alpha:.65] setFill];
    [outline fill];
    [[NSColor colorWithWhite:1 alpha:.35] setStroke];
    outline.lineWidth = MAX(1, w / 100);
    [outline stroke];

    CGFloat pad = h * .014;
    NSRect fill = NSInsetRect(track, pad, pad);
    if (self.mode == 1) {
        CGFloat offset = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? .5 :
            (1 - cos(NSProcessInfo.processInfo.systemUptime * 4)) / 2;
        fill.origin.x += fill.size.width * .65 * offset;
        fill.size.width *= .35;
    } else {
        // A thicker bar must not make a just-started transfer look further along.
        fill.size.width = MAX(w * .054, NSWidth(fill) * self.percent / 100.0);
    }
    [(self.mode == 3 ? NSColor.systemOrangeColor : NSColor.systemGreenColor) setFill];
    radius = MIN(NSHeight(fill), NSWidth(fill)) / 2;
    [[NSBezierPath bezierPathWithRoundedRect:fill xRadius:radius yRadius:radius] fill];
}
@end

void setDownKyiProgress(int state, int percent) {
    static NSTimer *animation;
    NSDockTile *tile = NSApp.dockTile;
    [animation invalidate];
    animation = nil;
    if (!state) {
        tile.contentView = nil;
        [tile display];
        return;
    }
    DKDownloadTile *view = (DKDownloadTile *)tile.contentView;
    if (![view isKindOfClass:DKDownloadTile.class]) {
        view = [[[DKDownloadTile alloc] initWithFrame:(NSRect){NSZeroPoint, tile.size}] autorelease];
        tile.contentView = view;
    }
    view.mode = state;
    view.percent = percent;
    [tile display];
    if (state == 1 && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        animation = [NSTimer scheduledTimerWithTimeInterval:1.0/12 repeats:YES block:^(NSTimer *timer) {
            [NSApp.dockTile display];
        }];
        animation.tolerance = .015;
    }
}
