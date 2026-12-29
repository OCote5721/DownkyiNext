#import <Cocoa/Cocoa.h>

// NSAlert restores the app icon for nil. Keep the system sheet and its
// button layout, collapsing only the separate icon row when present.
@interface DKWarningAlert : NSAlert
@property(nonatomic) BOOL informational;
@property(nonatomic, assign) NSButton *safeButton; // Owned by NSAlert.
@end
