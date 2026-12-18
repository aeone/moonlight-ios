//
//  SceneDelegate.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "SceneDelegate.h"
#import "AppDelegate.h"
#if DEBUG
#import "StreamFrameViewController.h"
#endif

@implementation SceneDelegate {
#if DEBUG
    UIWindow *_previewWindow;
#endif
}

// Apps built with the iOS 27 SDK must adopt the UIScene life cycle or UIKit will
// terminate them at launch. UIKit creates our window from the storyboard named in
// the scene manifest in our Info.plist, so we only need to handle quick actions.

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
#if DEBUG
    if ([[NSProcessInfo processInfo].arguments containsObject:@"-laptopPreview"] && [scene isKindOfClass:[UIWindowScene class]]) {
        _previewWindow = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
        StreamFrameViewController *vc = [[StreamFrameViewController alloc] init];
        vc.streamConfig = [[StreamConfiguration alloc] init];
        _previewWindow.rootViewController = vc;
        _previewWindow.windowLevel = UIWindowLevelNormal + 1;
        _previewWindow.hidden = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [self->_previewWindow makeKeyAndVisible]; });
    }
#endif
    // Handle being launched from a home screen quick action
    UIApplicationShortcutItem* shortcut = connectionOptions.shortcutItem;
    if (shortcut != nil) {
        AppDelegate* appDelegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
        appDelegate.pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"];
    }
}

- (void)windowScene:(UIWindowScene *)windowScene performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL succeeded))completionHandler {
    AppDelegate* appDelegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    appDelegate.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    appDelegate.shortcutCompletionHandler = completionHandler;
}

@end


// ---------------------------------------------------------------------------------------------
NSString *const ExternalDisplayChangedNotification = @"ExternalDisplayChanged";
static UIWindow *gExternalWindow;

UIView *ExternalDisplayHostView(void) {
    return gExternalWindow.rootViewController.view;
}

@implementation ExternalSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = UIColor.blackColor;
    w.rootViewController = vc;
    w.hidden = NO;           // visible, but not key: the phone's window keeps the keyboard and touches
    gExternalWindow = w;
    [[NSNotificationCenter defaultCenter] postNotificationName:ExternalDisplayChangedNotification object:nil];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    gExternalWindow = nil;
    [[NSNotificationCenter defaultCenter] postNotificationName:ExternalDisplayChangedNotification object:nil];
}
@end
