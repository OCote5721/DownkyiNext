#import <Cocoa/Cocoa.h>

@interface DKQueueSelection : NSObject
@property(nonatomic) NSInteger index;
@end

@implementation DKQueueSelection
- (void)choose:(NSMenuItem *)sender { self.index = sender.tag; }
@end

// Wails uses a full-size content view. DOM bounds are measured down from its top.
int showDownKyiQueueMenu(void *ptr, double right, double top, double bottom, const char *json) {
    NSWindow *window = (NSWindow *)ptr;
    NSView *view = window.contentView;
    if (!view || !window.visible) return -2;
    @autoreleasepool {
        NSData *data = [NSData dataWithBytes:json length:strlen(json)];
        NSArray *rows = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (!rows.count) return -2;
        DKQueueSelection *selection = [[[DKQueueSelection alloc] init] autorelease];
        selection.index = -1;
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        menu.appearance = window.effectiveAppearance;
        menu.autoenablesItems = NO;
        menu.minimumWidth = 172;
        for (NSUInteger i = 0; i < rows.count; i++) {
            NSDictionary *row = rows[i];
            if ([row[@"divider"] boolValue]) [menu addItem:NSMenuItem.separatorItem];
            NSString *title = row[@"title"];
            // Keep the extension visible even when an attachment has a long name.
            NSString *label = title;
            if (title.length > 36) {
                NSRange cut = [title rangeOfComposedCharacterSequencesForRange:NSMakeRange(19, title.length - 32)];
                label = [title stringByReplacingCharactersInRange:cut withString:@"…"];
            }
            NSMenuItem *item = [menu addItemWithTitle:label action:@selector(choose:) keyEquivalent:@""];
            item.tag = i;
            item.target = selection;
            item.enabled = ![row[@"disabled"] boolValue];
            item.image = [NSImage imageWithSystemSymbolName:row[@"icon"] accessibilityDescription:nil];
            if (label != title) item.toolTip = title;
        }
        NSSize size = menu.size;
        CGFloat x = MAX(6, right - size.width);
        CGFloat y = bottom + 5;
        if (y + size.height > NSHeight(view.bounds) && top >= size.height + 5) {
            y = top - size.height - 5;
        }
        NSPoint origin = NSMakePoint(x, view.isFlipped ? y : NSHeight(view.bounds) - y);
        [menu popUpMenuPositioningItem:nil atLocation:origin inView:view];
        return (int)selection.index;
    }
}

extern void downKyiAlertResult(uintptr_t handle, int confirmed);

// NSAlert restores the app icon for nil. Keep the system sheet and its
// button layout, collapsing only the separate icon row when present.
@interface DKWarningAlert : NSAlert
@end

@implementation DKWarningAlert
- (void)layout {
    [super layout];
    // Preserve the native control height when removing the tinted bezel.
    // NSAlert restores title attributes during each layout pass.
    for (NSButton *button in self.buttons) {
        if (button.bordered) {
            CGFloat height = MAX(24, NSHeight(button.bounds));
            button.bordered = NO;
            [button.heightAnchor constraintEqualToConstant:height].active = YES;
            button.wantsLayer = YES;
            button.layer.cornerRadius = height * 0.5;
        }
        NSColor *fill = button == self.buttons.firstObject
            ? [NSColor colorWithSRGBRed:0.37 green:0.38 blue:0.41 alpha:1]
            : [NSColor colorWithSRGBRed:0.78 green:0.13 blue:0.17 alpha:1];
        button.layer.backgroundColor = fill.CGColor;
        NSMutableAttributedString *label = [[button.attributedTitle mutableCopy] autorelease];
        [label addAttribute:NSForegroundColorAttributeName value:NSColor.whiteColor range:NSMakeRange(0, label.length)];
        button.attributedTitle = label;
    }

    NSView *body = self.window.contentView;
    // Leave unknown system layouts intact, including side-by-side icons.
    if (body.isFlipped || !body.autoresizesSubviews) return;
    NSImageView *icon = nil;
    CGFloat top = 0;
    for (NSView *view in body.subviews) {
        if (view.hidden) continue;
        if ([view isKindOfClass:NSImageView.class]) {
            if (icon) return;
            icon = (NSImageView *)view;
        } else {
            top = MAX(top, NSMaxY(view.frame));
        }
    }
    if (!icon || top <= 0 || NSMinY(icon.frame) < top) return;
    CGFloat margin = NSHeight(body.bounds) - NSMaxY(icon.frame);
    if (margin < 0) return;
    icon.hidden = YES;
    // Keep the controls anchored to the bottom while trimming the top.
    BOOL autoresizes = body.autoresizesSubviews;
    body.autoresizesSubviews = NO;
    [self.window setContentSize:NSMakeSize(NSWidth(body.bounds), ceil(top + margin))];
    body.autoresizesSubviews = autoresizes;
}
@end

// Fit one line using the alert's actual font, retaining both the title and
// the file extension. Never split a composed character (including emoji).
static NSString *queueDisplayName(NSString *name, NSFont *font, CGFloat width) {
    NSDictionary *attributes = @{ NSFontAttributeName: font };
    if ([name sizeWithAttributes:attributes].width <= width) return name;
    NSUInteger left = 0, right = name.length;
    NSString *result = @"…";
    for (NSUInteger i = 0; left < right; i++) {
        if (i % 3 == 1) {
            right = [name rangeOfComposedCharacterSequenceAtIndex:right - 1].location;
        } else {
            left = NSMaxRange([name rangeOfComposedCharacterSequenceAtIndex:left]);
        }
        NSString *candidate = [NSString stringWithFormat:@"%@…%@", [name substringToIndex:left], [name substringFromIndex:right]];
        if ([candidate sizeWithAttributes:attributes].width > width) break;
        result = candidate;
    }
    return result;
}

void showDownKyiAlert(void *ptr, const char *title, const char *message,
                           const char *confirm, const char *cancel, uintptr_t handle) {
    NSWindow *window = (NSWindow *)ptr;
    if (!window.visible || window.attachedSheet) {
        downKyiAlertResult(handle, 0);
        return;
    }
    @autoreleasepool {
        DKWarningAlert *alert = [[DKWarningAlert alloc] init];
        alert.messageText = [NSString stringWithUTF8String:title];
        NSString *text = [NSString stringWithUTF8String:message];
        NSRange split = [text rangeOfString:@"\n\n" options:NSBackwardsSearch];
        alert.informativeText = split.location == NSNotFound ? text : [text substringFromIndex:NSMaxRange(split)];
        alert.icon = [[[NSImage alloc] initWithSize:NSMakeSize(1, 1)] autorelease];
        NSButton *safe = [alert addButtonWithTitle:[NSString stringWithUTF8String:cancel]];
        NSButton *remove = [alert addButtonWithTitle:[NSString stringWithUTF8String:confirm]];
        remove.accessibilityHelp = alert.informativeText;
        remove.keyEquivalent = @"";
        safe.keyEquivalent = @"\r";
        alert.window.appearance = window.effectiveAppearance;
        alert.window.initialFirstResponder = safe;
        if (split.location != NSNotFound) {
            [alert layout];
            CGFloat width = 220;
            NSFont *font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
            for (NSView *view in alert.window.contentView.subviews) {
                if (![view isKindOfClass:NSTextField.class]) continue;
                NSTextField *field = (NSTextField *)view;
                if (![field.stringValue isEqualToString:alert.informativeText] || NSWidth(field.bounds) < 80) continue;
                font = field.font ?: font;
                width = NSWidth(field.bounds) - 6;
                break;
            }
            NSString *name = [text substringToIndex:split.location];
            name = [[name componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
            alert.informativeText = [queueDisplayName(name, font, width) stringByAppendingString:[text substringFromIndex:split.location]];
        }
        // The safe button owns Return. Route Escape to it as well, even
        // when the second button is labelled “取消下载”.
        id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskLeftMouseDown
            handler:^NSEvent *(NSEvent *event) {
            if (event.window != alert.window) return event;
            if (event.type == NSEventTypeLeftMouseDown) {
                NSPoint point = [remove convertPoint:event.locationInWindow fromView:nil];
                if (event.clickCount > 1 && NSPointInRect(point, remove.bounds)) return nil;
                return event;
            }
            if (![event.charactersIgnoringModifiers isEqualToString:@"\033"]) return event;
            [safe performClick:nil];
            return nil;
        }];
        [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
            [NSEvent removeMonitor:monitor];
            downKyiAlertResult(handle, response == NSAlertSecondButtonReturn);
            [alert release];
        }];
        alert.window.defaultButtonCell = safe.cell;
    }
}
