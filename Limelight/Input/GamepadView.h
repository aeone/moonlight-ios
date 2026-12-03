//  GamepadView.h
//  Touch gamepad for the bottom half of the laptop view: two sticks, d-pad,
//  ABXY, bumpers, triggers, start/back/guide. Drives the OSC controller.

#import <UIKit/UIKit.h>

@class ControllerSupport;
@class Controller;

NS_ASSUME_NONNULL_BEGIN

@interface GamepadView : UIView
- (instancetype)initWithControllerSupport:(ControllerSupport *)support controller:(Controller *)controller;
- (void)releaseAll;
@end

NS_ASSUME_NONNULL_END
