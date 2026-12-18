//  A companion tab that is just the iOS keyboard: what is typed goes to the host as text, and
//  Return, Backspace and Tab go as keys.

#import <UIKit/UIKit.h>

@interface SystemKeyboardView : UIView <UIKeyInput>
- (void)showKeyboard;
- (void)hideKeyboard;
@end
