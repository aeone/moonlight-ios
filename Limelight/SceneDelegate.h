//
//  SceneDelegate.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>

@property (strong, nonatomic) UIWindow *window;

@end

// A screen plugged into the phone: the stream is shown there and the phone keeps the companion.
extern NSString *const ExternalDisplayChangedNotification;
UIView *ExternalDisplayHostView(void);   // nil when no external screen is connected

@interface ExternalSceneDelegate : UIResponder <UIWindowSceneDelegate>
@end
