//  LaptopKeyboardView.h
//  A full-size on-screen QWERTY keyboard for the half-folded laptop view.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LaptopKeyboardView : UIView

// Releases any held keys and modifiers (call when the view goes away).
- (void)releaseAllKeys;

@end

NS_ASSUME_NONNULL_END
