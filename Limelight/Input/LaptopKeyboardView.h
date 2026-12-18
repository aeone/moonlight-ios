//  LaptopKeyboardView.h
//  A full-size on-screen QWERTY keyboard for the half-folded laptop view.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LaptopKeyboardView : UIView

// Releases any held keys and modifiers (call when the view goes away).
- (void)releaseAllKeys;

// Mac labels (control, command, option) for the ctrl, win and alt keys, for a Sill Mac host.
// Every keyboard, now and later, follows it.
+ (void)setMacLabels:(BOOL)mac;

@end

NS_ASSUME_NONNULL_END
