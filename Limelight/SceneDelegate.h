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

// A screen plugged into the phone. By default the stream moves there and the phone becomes the
// companion (the panes where the stream was). With ExternalDisplayPhoneShowsStreamKey on, the phone
// keeps the stream (and its touch input) and the external screen shows a copy of it.
extern NSString *const ExternalDisplayChangedNotification;   // also posted when that choice changes
extern NSString *const ExternalDisplayPhoneShowsStreamKey;   // NSUserDefaults BOOL, default NO
UIView *ExternalDisplayHostView(void);   // nil when no external screen is connected; keeps every subview filling it

@interface ExternalSceneDelegate : UIResponder <UIWindowSceneDelegate>
@end
