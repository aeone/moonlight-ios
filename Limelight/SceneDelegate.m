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
        _previewWindow.rootViewController = [self previewStreamController];
        _previewWindow.windowLevel = UIWindowLevelNormal + 1;
        _previewWindow.hidden = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [self->_previewWindow makeKeyAndVisible]; });
        // -previewRestart: a second stream screen replaces the first after a few seconds, as when a
        // stream ends and the next one starts (the app's storyboard loads its view at 414 x 896)
        if ([[NSProcessInfo processInfo].arguments containsObject:@"-previewRestart"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                StreamFrameViewController *next = [self previewStreamController];
                next.view.frame = CGRectMake(0, 0, 414, 896);
                self->_previewWindow.rootViewController = next;
            });
        }
    }
    // -uiOrientation portrait|upsideDown|landscapeLeft|landscapeRight: turn the interface, for
    // simulator screenshots of each orientation
    NSString *turn = [[NSUserDefaults standardUserDefaults] stringForKey:@"uiOrientation"];
    if (turn.length > 0 && [scene isKindOfClass:[UIWindowScene class]]) {
        NSDictionary *masks = @{ @"portrait": @(UIInterfaceOrientationMaskPortrait),
                                 @"upsideDown": @(UIInterfaceOrientationMaskPortraitUpsideDown),
                                 @"landscapeLeft": @(UIInterfaceOrientationMaskLandscapeLeft),
                                 @"landscapeRight": @(UIInterfaceOrientationMaskLandscapeRight) };
        UIInterfaceOrientationMask mask = [masks[turn] unsignedIntegerValue];
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (mask != 0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [ws requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask]
                                        errorHandler:^(NSError *error) { NSLog(@"uiOrientation %@: %@", turn, error); }];
        });
    }
#endif
    // Handle being launched from a home screen quick action
    UIApplicationShortcutItem* shortcut = connectionOptions.shortcutItem;
    if (shortcut != nil) {
        AppDelegate* appDelegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
        appDelegate.pcUuidToLoad = (NSString*)[shortcut.userInfo objectForKey:@"UUID"];
    }
}

#if DEBUG
- (StreamFrameViewController *)previewStreamController {
    StreamFrameViewController *vc = [[StreamFrameViewController alloc] init];
    vc.streamConfig = [[StreamConfiguration alloc] init];
    vc.streamConfig.width = 1920;     // a 16:9 stream, so the stand-in video layer has a shape
    vc.streamConfig.height = 1080;
    return vc;
}
#endif

- (void)windowScene:(UIWindowScene *)windowScene performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL succeeded))completionHandler {
    AppDelegate* appDelegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    appDelegate.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    appDelegate.shortcutCompletionHandler = completionHandler;
}

@end


// ---------------------------------------------------------------------------------------------
NSString *const ExternalDisplayChangedNotification = @"ExternalDisplayChanged";
NSString *const ExternalDisplayPhoneShowsStreamKey = @"ExternalDisplayPhoneShowsStream";
static UIWindow *gExternalWindow;

// The external screen's root: whatever is put in it (the stream view, or the copy of it) fills it,
// including when the screen's size arrives after the view was added (a new screen is laid out late)
// or changes. The phone's own layout passes don't run then, so this is the only thing that keeps the
// stream the size of the screen.
@interface ExternalHostViewController : UIViewController
@end

@implementation ExternalHostViewController
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    for (UIView *v in self.view.subviews) {
        if (!CGAffineTransformIsIdentity(v.transform)) v.transform = CGAffineTransformIdentity;
        if (!CGRectEqualToRect(v.frame, b)) v.frame = b;
        if ([v isKindOfClass:[UIScrollView class]]) {
            // the stream in absolute touch mode: a zoomable scroll view around the stream view
            UIScrollView *sc = (UIScrollView *)v;
            UIView *inner = sc.subviews.firstObject;
            if (inner != nil && !CGSizeEqualToSize(sc.contentSize, b.size)) {
                [sc setZoomScale:1.0f animated:NO];
                inner.frame = CGRectMake(0, 0, b.size.width, b.size.height);
                sc.contentSize = b.size;
            }
        }
    }
}
@end

UIView *ExternalDisplayHostView(void) {
    return gExternalWindow.rootViewController.view;
}

@implementation ExternalSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *vc = [[ExternalHostViewController alloc] init];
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
