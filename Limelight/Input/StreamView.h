//
//  StreamView.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "Moonlight-Swift.h"
#import "StreamConfiguration.h"

@protocol UserInteractionDelegate <NSObject>

- (void) userInteractionBegan;
- (void) userInteractionEnded;

@end

#if TARGET_OS_TV
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate>
#else
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate>
#endif

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig;
- (void) showOnScreenControls;
- (OnScreenControlsLevel) getCurrentOscState;
- (void) setOnScreenControlsSuppressed:(BOOL)suppressed;
- (CGSize) getVideoAreaSize;
// The video's size in pixels, when it is known only once the stream runs (a Sill Mac)
- (void) setVideoWidth:(int)width height:(int)height;
- (CALayer *) videoDisplayLayer;
// Zoom mode: magnify the video by this factor over the fitted size (1 = fitted; 0 or 1 = off), showing the part
// around zoomCenter (0..1 of the video in each direction). The touches on the stream are not mapped while zoomed.
- (void)setZoom:(CGFloat)zoom center:(CGPoint)center;
- (CGFloat)zoomForNativePixels;   // the factor at which one video pixel is one screen pixel
- (CGRect)zoomViewport;           // the visible part of the video, 0..1
- (CGFloat)currentZoom;
- (CGPoint)currentZoomCenter;

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;
#endif

@end
