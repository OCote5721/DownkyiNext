#import <Cocoa/Cocoa.h>

extern void downKyiTrayCommand(const char *command);

@interface DKStatusMenu : NSObject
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
    NSImage *icon = [NSImage imageWithSystemSymbolName:@"tray.and.arrow.down" accessibilityDescription:@"DownKyi Next"];
    button.image = [icon imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium]];
    button.image.template = YES;
    button.toolTip = @"DownKyi Next";
    [button setAccessibilityLabel:@"DownKyi Next"];
    button.target = self;
    button.action = @selector(click:);
    [button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(remove:)
        name:NSApplicationWillTerminateNotification object:nil];
}

- (void)click:(NSStatusBarButton *)sender {
    NSEvent *event = NSApp.currentEvent;
    if (event.type == NSEventTypeRightMouseUp || (event.modifierFlags & NSEventModifierFlagControl)) {
        [sender highlight:YES];
        NSPoint anchor = NSMakePoint(0, sender.flipped ? NSHeight(sender.bounds) : 0);
        [self.menu popUpMenuPositioningItem:nil atLocation:anchor inView:sender];
        [sender highlight:NO];
    } else {
        downKyiTrayCommand("show");
    }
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
    if (self.item) [NSStatusBar.systemStatusBar removeStatusItem:self.item];
    self.item = nil;
}

- (void)dealloc {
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
