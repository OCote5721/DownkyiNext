#import <Cocoa/Cocoa.h>

extern void downKyiTrayCommand(const char *command);

// The two lobes of the DownKyi mark (frontend/public/DownKyi.png).
// Leave the K transparent and keep its stem wide enough at 1x.
static NSImage *downKyiStatusIcon(void) {
    NSImage *image = [NSImage imageWithSize:NSMakeSize(18, 18) flipped:YES drawingHandler:^BOOL(NSRect rect) {
        NSBezierPath *mark = [NSBezierPath bezierPath];
        [mark moveToPoint:NSMakePoint(3, 2.5)];
        [mark curveToPoint:NSMakePoint(5.4, 1.2) controlPoint1:NSMakePoint(3, 1.2) controlPoint2:NSMakePoint(4.3, .55)];
        [mark lineToPoint:NSMakePoint(10.5, 4.3)];
        [mark lineToPoint:NSMakePoint(7, 8.2)];
        [mark lineToPoint:NSMakePoint(7, 4)];
        [mark lineToPoint:NSMakePoint(5.5, 4)];
        [mark lineToPoint:NSMakePoint(5.5, 14)];
        [mark lineToPoint:NSMakePoint(7, 14)];
        [mark lineToPoint:NSMakePoint(7, 9.8)];
        [mark lineToPoint:NSMakePoint(10.5, 13.7)];
        [mark lineToPoint:NSMakePoint(5.4, 16.8)];
        [mark curveToPoint:NSMakePoint(3, 15.5) controlPoint1:NSMakePoint(4.3, 17.45) controlPoint2:NSMakePoint(3, 16.8)];
        [mark closePath];
        [mark moveToPoint:NSMakePoint(8.3, 9)];
        [mark lineToPoint:NSMakePoint(11.9, 5.15)];
        [mark lineToPoint:NSMakePoint(16, 7.65)];
        [mark curveToPoint:NSMakePoint(16, 10.35) controlPoint1:NSMakePoint(17, 8.25) controlPoint2:NSMakePoint(17, 9.75)];
        [mark lineToPoint:NSMakePoint(11.9, 12.85)];
        [mark closePath];
        [NSColor.blackColor setFill];
        [mark fill];
        return YES;
    }];
    image.template = YES;
    image.accessibilityDescription = @"DownKyi Next";
    return image;
}

@interface DKStatusMenu : NSObject <NSMenuDelegate>
@property(nonatomic, retain) id clickMonitor;
@property(nonatomic, retain) NSStatusItem *item;
@property(nonatomic, retain) NSMenu *menu;
@property(nonatomic, retain) NSMenuItem *queueItem;
@end

@implementation DKStatusMenu

- (NSMenuItem *)addCommand:(NSString *)command title:(NSString *)title symbol:(NSString *)symbol {
    NSMenuItem *entry = [self.menu addItemWithTitle:title action:@selector(choose:) keyEquivalent:@""];
    entry.target = self;
    entry.representedObject = command;
    entry.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    return entry;
}

- (instancetype)init {
    if ((self = [super init])) {
        self.menu = [[[NSMenu alloc] initWithTitle:@"DownKyi Next"] autorelease];
        [self addCommand:@"show" title:@"显示主窗口" symbol:@"macwindow"];
        self.queueItem = [self addCommand:@"queue" title:@"下载队列" symbol:@"list.bullet"];
        [self addCommand:@"settings" title:@"设置" symbol:@"gearshape"];
        [self.menu addItem:NSMenuItem.separatorItem];
        [self addCommand:@"quit" title:@"退出 DownKyi Next" symbol:@"power"];
    }
    return self;
}

- (void)install {
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSStatusBarButton *button = self.item.button;
    button.image = downKyiStatusIcon();
    button.toolTip = @"DownKyi Next";
    [button setAccessibilityLabel:@"DownKyi Next"];
    button.target = self;
    button.action = @selector(click:);
    [button sendActionOn:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown];
    // Attach before AppKit handles the press. NSStatusItem then chooses the
    // screen, anchor and highlight, including menu bars on secondary displays.
    self.menu.delegate = self;
    NSStatusItem *item = self.item;
    NSMenu *menu = self.menu;
    self.clickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown) handler:^NSEvent *(NSEvent *event) {
        if (event.window == button.window && event.window != nil) {
            BOOL context = event.type == NSEventTypeRightMouseDown ||
                (event.modifierFlags & NSEventModifierFlagControl);
            item.menu = context ? menu : nil;
        }
        return event;
    }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(remove:)
        name:NSApplicationWillTerminateNotification object:nil];
}

- (void)click:(NSStatusBarButton *)sender {
    downKyiTrayCommand("show");
}

- (void)menuDidClose:(NSMenu *)menu {
    self.item.menu = nil;
}

- (void)choose:(NSMenuItem *)sender {
    downKyiTrayCommand([sender.representedObject UTF8String]);
}

- (void)updateCount:(int)count tooltip:(NSString *)tip {
    self.item.button.toolTip = tip;
    [self.item.button setAccessibilityValue:tip];
    NSString *label = count > 0 ? [NSString stringWithFormat:@"下载队列（%d）", count] : @"下载队列";
    if (![self.queueItem.title isEqualToString:label]) self.queueItem.title = label;
}

- (void)remove:(NSNotification *)notification {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (self.clickMonitor) [NSEvent removeMonitor:self.clickMonitor];
    self.clickMonitor = nil;
    self.menu.delegate = nil;
    self.item.menu = nil;
    if (self.item) [NSStatusBar.systemStatusBar removeStatusItem:self.item];
    self.item = nil;
}

- (void)dealloc {
    [_clickMonitor release];
    [_item release];
    [_menu release];
    [_queueItem release];
    [super dealloc];
}
@end

// NSStatusBarButton does not retain its target. Keep one controller for the app lifetime.
static DKStatusMenu *statusMenu;

void installDownKyiTray(void) {
    if (statusMenu) return;
    statusMenu = [[DKStatusMenu alloc] init];
    [statusMenu install];
}

void updateDownKyiTray(int count, const char *tip) {
    [statusMenu updateCount:count tooltip:[NSString stringWithUTF8String:tip]];
}
