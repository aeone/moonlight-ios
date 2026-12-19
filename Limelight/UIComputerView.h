//
//  UIComputerView.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/22/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "TemporaryHost.h"

@class SillMac;

@protocol HostCallback <NSObject>

- (void) hostClicked:(TemporaryHost*)host view:(UIView*)view;
- (void) hostLongClicked:(TemporaryHost*)host view:(UIView*)view;
- (void) addHostClicked;
#if !TARGET_OS_TV
// A Sill for Mac host (Limelight/Sill/SillHub.swift).
- (void) sillMacClicked:(SillMac*)mac view:(UIView*)view;
- (void) sillMacLongClicked:(SillMac*)mac view:(UIView*)view;
#endif

@end

#if !TARGET_OS_TV
@interface UIComputerView : UIButton <UIContextMenuInteractionDelegate>
#else
@interface UIComputerView : UIButton
#endif

- (id) initWithComputer:(TemporaryHost*)host andCallback:(id<HostCallback>)callback;
- (id) initForAddWithCallback:(id<HostCallback>)callback;
#if !TARGET_OS_TV
- (id) initWithSillMac:(SillMac*)mac andCallback:(id<HostCallback>)callback;
/// Shows it as the host whose apps are on screen
- (void) setChosen:(BOOL)chosen;
#endif

@end
