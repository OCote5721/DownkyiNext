#import "alert_darwin.h"

extern void downKyiAlertResult(uintptr_t handle, int confirmed);

// Only one update download is active. Fence queued progress callbacks by
// handle so a cancelled transfer cannot modify a later sheet.
static uintptr_t activeUpdate;
static DKWarningAlert *progressAlert;
static NSProgressIndicator *progressBar;
static NSTextField *progressText;

void beginDownKyiUpdate(void *ptr, uintptr_t handle, int install) {
    NSWindow *window = (NSWindow *)ptr;
    if (!window.visible || activeUpdate) {
        downKyiAlertResult(handle, 0);
        return;
    }
    @autoreleasepool {
        activeUpdate = handle;
        DKWarningAlert *alert = [[DKWarningAlert alloc] init];
        progressAlert = alert;
        alert.informational = YES;
        alert.alertStyle = NSAlertStyleInformational;
        alert.icon = [[[NSImage alloc] initWithSize:NSMakeSize(1, 1)] autorelease];
        alert.window.appearance = window.effectiveAppearance;
        alert.messageText = install ? @"正在准备安装" : @"正在下载更新包";
        NSView *content = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 240, 44)] autorelease];
        progressBar = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 24, 240, 16)] autorelease];
        progressBar.style = NSProgressIndicatorStyleBar;
        // Start empty so the connecting animation cannot overlap the first percentage.
        progressBar.indeterminate = install;
        if (install) [progressBar startAnimation:nil];
        progressBar.doubleValue = 0;
        [content addSubview:progressBar];
        progressText = [NSTextField labelWithString:install ? @"等待任务结束并校验更新包…" : @"正在连接 GitHub…"];
        progressText.frame = NSMakeRect(0, 0, 240, 20);
        progressText.alignment = NSTextAlignmentCenter;
        progressText.textColor = NSColor.secondaryLabelColor;
        progressText.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
        [content addSubview:progressText];
        alert.accessoryView = content;
        NSButton *cancel = [alert addButtonWithTitle:install ? @"取消安装" : @"取消下载"];
        cancel.keyEquivalent = @"\033";
        [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
            [progressBar stopAnimation:nil];
            progressBar = nil;
            progressText = nil;
            progressAlert = nil;
            activeUpdate = 0;
            downKyiAlertResult(handle, response == NSModalResponseStop);
            [alert release];
        }];
        alert.window.defaultButtonCell = nil;
    }
}

void advanceDownKyiUpdate(uintptr_t handle, int64_t received, int64_t total, int verifying) {
    if (activeUpdate != handle) return;
    BOOL indeterminate = verifying || (total <= 0 && received > 0);
    if (progressBar.indeterminate != indeterminate) {
        [progressBar stopAnimation:nil];
        progressBar.indeterminate = indeterminate;
        if (indeterminate) [progressBar startAnimation:nil];
    }
    if (verifying) {
        progressText.stringValue = @"正在校验 SHA-256…";
    } else if (total > 0) {
        progressBar.maxValue = total;
        progressBar.doubleValue = received;
        progressText.stringValue = [NSString stringWithFormat:@"%.1f / %.1f MB  ·  %.0f%%", received / 1e6, total / 1e6, 100.0 * received / total];
    } else if (received > 0) {
        progressText.stringValue = [NSString stringWithFormat:@"已下载 %.1f MB", received / 1e6];
    }
}

void finishDownKyiUpdate(uintptr_t handle) {
    if (activeUpdate != handle) return;
    NSWindow *sheet = progressAlert.window;
    [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseStop];
}
