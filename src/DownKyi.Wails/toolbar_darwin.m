#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
extern void downKyiNavigate(int);

@interface DKToolbar : NSObject <NSToolbarDelegate>
@property(nonatomic,retain) NSSegmentedControl *tabs;
@property(nonatomic,retain) NSToolbarItem *login;
@property(nonatomic,retain) NSMenuToolbarItem *more;
@end

@implementation DKToolbar
- (void)dealloc {
    [_tabs release];
    [_login release];
    [_more release];
    [super dealloc];
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[NSToolbarFlexibleSpaceItemIdentifier, @"tabs", NSToolbarFlexibleSpaceItemIdentifier, @"login", @"more"];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [self toolbarDefaultItemIdentifiers:toolbar];
}
- (void)selectTab:(NSSegmentedControl *)sender { downKyiNavigate((int)sender.selectedSegment); }
- (void)navigate:(id)sender { downKyiNavigate((int)[sender tag]); }
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)name willBeInsertedIntoToolbar:(BOOL)insert {
    if ([name isEqual:@"more"]) {
        self.more = [[[NSMenuToolbarItem alloc] initWithItemIdentifier:name] autorelease];
        _more.label = _more.toolTip = @"更多";
        _more.image = [NSImage imageWithSystemSymbolName:@"ellipsis.circle" accessibilityDescription:@"更多"];
        _more.autovalidates = NO;
        _more.showsIndicator = YES;
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"更多"] autorelease];
        for (NSString *label in @[@"B 站账号", @"工具箱"]) {
            NSMenuItem *entry = [menu addItemWithTitle:label action:@selector(navigate:) keyEquivalent:@""];
            entry.target = self;
            entry.tag = 3 + menu.numberOfItems;
            entry.image = [NSImage imageWithSystemSymbolName:entry.tag == 4 ? @"person.crop.circle" : @"wrench.and.screwdriver" accessibilityDescription:label];
        }
        _more.menu = menu;
        return _more;
    }
    NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:name] autorelease];
    item.autovalidates = NO;
    if ([name isEqual:@"tabs"]) {
        self.tabs = [NSSegmentedControl segmentedControlWithLabels:@[@"下载", @"下载队列", @"设置"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(selectTab:)];
        _tabs.controlSize = NSControlSizeLarge;
        // Reserve space for the transfer badge without moving adjacent tabs.
        [_tabs setWidth:99 forSegment:1];
        [_tabs.widthAnchor constraintEqualToConstant:219].active = YES;
        item.label = @"主导航";
        item.view = _tabs;
    } else {
        self.login = item;
        item.tag = 3;
        item.target = self;
        item.action = @selector(navigate:);
        item.label = @"扫码登录 B 站";
        item.image = [NSImage imageWithSystemSymbolName:@"qrcode" accessibilityDescription:item.label];
    }
    return item;
}
@end

bool updateDownKyiToolbar(void *ptr, int tab, bool loggedIn, bool modal, int theme, int transfers) {
    if (@available(macOS 26.0, *)) {
        NSWindow *window = (NSWindow *)ptr;
        if (!window) return false;
        static char key;
        DKToolbar *owner = objc_getAssociatedObject(window, &key);
        if (!owner) {
            owner = [[[DKToolbar alloc] init] autorelease];
            objc_setAssociatedObject(window, &key, owner, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSToolbar *bar = [[[NSToolbar alloc] initWithIdentifier:@"DownKyi.Main"] autorelease];
            bar.delegate = owner;
            bar.displayMode = NSToolbarDisplayModeIconOnly;
            bar.centeredItemIdentifiers = [NSSet setWithObject:@"tabs"];
            window.toolbarStyle = NSWindowToolbarStyleUnified;
            window.toolbar = bar;
            bar.visible = YES;
        }
        window.appearance = theme ? [NSAppearance appearanceNamed:theme == 2 ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua] : nil;
        NSString *hint = transfers > 0 ? [NSString stringWithFormat:@"下载中 %d 项", transfers] : nil;
        // Use a circled digit in the native label so it follows the segment's tint.
        NSString *label = @"下载队列";
        if (transfers > 0) {
            NSString *digits = @"❶❷❸❹❺❻❼❽❾❿";
            NSString *count = transfers <= digits.length ? [digits substringWithRange:NSMakeRange(transfers - 1, 1)] : @(transfers).stringValue;
            label = [NSString stringWithFormat:@"%@ %@", label, count];
        }
        [owner.tabs setLabel:label forSegment:1];
        [owner.tabs setToolTip:hint forSegment:1];
        owner.tabs.selectedSegment = tab >= 0 && tab < 3 ? tab : -1;
        owner.tabs.enabled = owner.login.enabled = owner.more.enabled = !modal;
        owner.login.label = owner.login.toolTip = loggedIn ? @"B 站账号" : @"扫码登录 B 站";
        owner.login.image = [NSImage imageWithSystemSymbolName:loggedIn ? @"person.crop.circle.badge.checkmark" : @"qrcode" accessibilityDescription:owner.login.label];
        return owner.tabs && owner.login && owner.more;
    }
    return false;
}
