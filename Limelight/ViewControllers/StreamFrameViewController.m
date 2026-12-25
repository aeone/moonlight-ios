//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "SceneDelegate.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#if !TARGET_OS_TV
#import "AppDelegate.h"
#import "LaptopKeyboardView.h"
#import "TrackpadView.h"
#if !TARGET_OS_TV
#import <CoreMotion/CoreMotion.h>
#endif
#import "GamepadView.h"
#import "DeckView.h"
#import "InstrumentsView.h"
#import "ZoomView.h"
#import "SVGIcon.h"
#import "SystemKeyboardView.h"
#endif

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if !TARGET_OS_TV
#import <AVKit/AVKit.h>
#endif

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif
#import "SillInputHook.h"

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
// How far a swipe from the left edge must go to end the stream. Taps and short
// drags near the edge (like on a dock at the side of the host's desktop) stay
// well under this, while a deliberate swipe easily covers it.
static const CGFloat MIN_EXIT_SWIPE_DISTANCE = 100;
#endif

#if !TARGET_OS_TV
static int gHalf;            // 1: layout drawn upside down (forced portrait lands the wrong way up)
static BOOL gRot;            // laptop layout drawn rotated a quarter turn (fold runs up and down in the interface)

// What the pane needs from the stream controller
@class StreamFrameViewController;
@interface StreamFrameViewController (PaneAccess)
- (ControllerSupport *)paneControllerSupport;
- (StreamView *)paneStreamView;
- (NSString *)paneHost;
- (SillSession *)paneSillSession;
- (BOOL)paneIsSill;
- (BOOL)paneFullKeyboardAvailable;
- (void)place:(UIView *)v rect:(CGRect)r;
- (CGRect)paneBarRect:(CGRect)r;
- (void)paneModeChosen:(id)pane;
@end

// One companion pane: a mode switcher bar and the view for the chosen mode. The phone has one below
// the stream, and a second above it when the stream is on an external screen.
// 0 keyboard + trackpad, 1 gamepad, 2 deck, 3 Star Citizen telemetry deck (opened from Settings > Other, no tab of its own),
// 4 WoW page (8744), 5 zoom + minimap, 6 WoW page between the two halves of a gamepad, 7 settings,
// 8 System page (8744/sys.html: windows, shortcuts, Start menu, tray), 10 Sill controls (a Mac's windows, apps and menus),
// 11 the iOS keyboard, 12 the full keyboard + trackpad on the whole phone screen in landscape (only
// while the stream is on an external screen and the phone is opened flat)
@interface CompanionPane : NSObject
@property (nonatomic) NSInteger mode;
@property (nonatomic, readonly) UISegmentedControl *control;
- (instancetype)initWithController:(StreamFrameViewController *)vc mode:(NSInteger)mode;
- (void)install;
- (void)remove;
- (void)chooseMode:(NSInteger)mode;
- (void)refreshTabs;
- (void)layoutInRect:(CGRect)pane full:(CGRect)full bottom:(BOOL)bottom;
+ (BOOL)mode:(NSInteger)a conflictsWith:(NSInteger)b;
@end

@implementation CompanionPane {
    __weak StreamFrameViewController *_vc;
    LaptopKeyboardView *_kb;
    TrackpadView *_trackpad;
    GamepadView *_gamepad;
    InstrumentsSettingsView *_prefs;
    DeckView *_deck;
    InstrumentsView *_instruments;
    SCInputSender *_scInput;
    ZoomView *_zoom;
    SillControlsView *_sill;        // the top pane's full page (mode 10), or the panel over the keyboard
    SillSideBar *_sillBar;          // Windows, Apps, Menu, Mac beside the trackpad
    SystemKeyboardView *_sysKb;
    UISegmentedControl *_control;
    NSArray<NSNumber *> *_tabsShown;   // the modes the bar was built with
}

- (instancetype)initWithController:(StreamFrameViewController *)vc mode:(NSInteger)mode {
    self = [super init];
    _vc = vc; _mode = mode;
    return self;
}

- (UISegmentedControl *)control { return _control; }

- (void)makeControl:(NSArray *)items {
    _tabsShown = [self tabModes];
    _control = [[UISegmentedControl alloc] initWithItems:items];
    _control.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _control.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
    _control.selectedSegmentTintColor = [UIColor colorWithWhite:0.45 alpha:1];
    [_control addTarget:self action:@selector(controlChanged:) forControlEvents:UIControlEventValueChanged];
    [_vc.view addSubview:_control];
}

// The tabs, left to right. A Mac (Sill) has no Windows helper pages: its controls sit beside the trackpad.
- (NSArray<NSNumber *> *)tabModes {
    NSMutableArray *m = [([_vc paneIsSill] ? @[@0, @11, @1, @2, @5, @7] : @[@0, @11, @1, @8, @9, @3, @2, @4, @6, @5, @7]) mutableCopy];
    if ([_vc paneFullKeyboardAvailable]) [m insertObject:@12 atIndex:1];
    return m;
}
static NSString *TabIcon(NSInteger m) {
    switch (m) {
        case 0: return @"keyboard"; case 1: return @"gamepad"; case 2: return @"buttons"; case 3: return @"gauge"; case 4: return @"wow";
        case 5: return @"zoom"; case 6: return @"wowpad"; case 7: return @"cog"; case 8: return @"system";
        case 9: return @"ship"; case 10: return @"system"; case 11: return @"typing"; case 12: return @"fullkb"; default: return @"cog";
    }
}

// The keyboard, the gamepad and the zoom minimap each can be in only one pane at a time
+ (NSInteger)groupOf:(NSInteger)m { return m == 0 || m == 12 ? 1 : (m == 1 || m == 6) ? 2 : m == 5 ? 3 : m == 11 ? 4 : 0; }
+ (BOOL)mode:(NSInteger)a conflictsWith:(NSInteger)b {
    NSInteger g = [self groupOf:a];
    return g != 0 && g == [self groupOf:b];
}

- (void)install {
    StreamFrameViewController *vc = _vc;
    UIView *host = vc.view;
    ControllerSupport *cs = [vc paneControllerSupport];
    if (_control == nil) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSNumber *m in [self tabModes]) [items addObject:[SVGIcon imageNamed:TabIcon(m.integerValue) pointSize:26]];
        [self makeControl:items];
    }
    if (_mode == 1 && [cs getOscController] != nil) {
        _gamepad = [[GamepadView alloc] initWithControllerSupport:cs controller:[cs getOscController]];
        [host addSubview:_gamepad];
    } else if (_mode == 6 && [cs getOscController] != nil) {
        _instruments = [[InstrumentsView alloc] initWithHost:[vc paneHost] port:8744 key:@"WowCompanionURL"];
        _instruments.fallbackURL = @"http://100.117.150.48:8744/";
        [host addSubview:_instruments];
        _gamepad = [[GamepadView alloc] initWithControllerSupport:cs controller:[cs getOscController]];
        _gamepad.sideWidth = 1;
        [host addSubview:_gamepad];
    } else if (_mode == 7) {
        _prefs = [[InstrumentsSettingsView alloc] initWithHost:[[vc paneHost] componentsSeparatedByString:@":"].firstObject];
        __weak CompanionPane *weakSelf = self;
        _prefs.onOpenTelemetry = ^{
            CompanionPane *s = weakSelf;
            if (s == nil) return;
            // after the tap finishes, so the settings view is not torn down inside its own button action
            dispatch_async(dispatch_get_main_queue(), ^{ [s chooseMode:3]; [s->_vc paneModeChosen:s]; });
        };
        [host addSubview:_prefs];
    } else if (_mode == 8) {
        _instruments = [[InstrumentsView alloc] initWithHost:[vc paneHost] port:8744 key:@"SystemURL" path:@"sys.html"];
        _instruments.fallbackURL = @"http://100.117.150.48:8744/sys.html";
        [host addSubview:_instruments];
    } else if (_mode == 9) {
        _instruments = [[InstrumentsView alloc] initWithHost:[vc paneHost] port:8744 key:@"StarCitizenURL" path:@"sc.html"];
        _instruments.fallbackURL = @"http://100.117.150.48:8744/sc.html";
        ControllerSupport *scs = [vc paneControllerSupport];
        _scInput = [[SCInputSender alloc] initWithSupport:scs controller:[scs getOscController]];
        SCInputSender *sender = _scInput;
        _instruments.onBridge = ^(NSDictionary *msg) { [sender handle:msg]; };
        [host addSubview:_instruments];
    } else if (_mode == 5) {
        _zoom = [[ZoomView alloc] initWithStreamView:[vc paneStreamView]];
        [host addSubview:_zoom];
    } else if (_mode == 3 || _mode == 4) {
        _instruments = _mode == 3
            ? [[InstrumentsView alloc] initWithHost:[vc paneHost]]
            : [[InstrumentsView alloc] initWithHost:[vc paneHost] port:8744 key:@"WowCompanionURL"];
        _instruments.fallbackURL = _mode == 3 ? @"http://100.117.150.48:8744/sct/" : @"http://100.117.150.48:8744/";
        [host addSubview:_instruments];
    } else if (_mode == 2) {
        _deck = [[DeckView alloc] initWithFrame:CGRectZero];
        [host addSubview:_deck];
    } else if (_mode == 10 && [vc paneSillSession] != nil) {
        _sill = [[SillControlsView alloc] initWithSession:[vc paneSillSession] page:0];
        [host addSubview:_sill];
    } else if (_mode == 11) {
        _sysKb = [[SystemKeyboardView alloc] initWithFrame:CGRectZero];
        [host addSubview:_sysKb];
    } else {
        if (_mode != 12 || ![vc paneFullKeyboardAvailable]) _mode = 0;
        _kb = [[LaptopKeyboardView alloc] initWithFrame:CGRectZero];
        _trackpad = [[TrackpadView alloc] initWithFrame:CGRectZero];
        [host addSubview:_kb];
        [host addSubview:_trackpad];
        if ([vc paneSillSession] != nil) {
            _sillBar = [[SillSideBar alloc] initWithSession:[vc paneSillSession]];
            __weak CompanionPane *weakSelf = self;
            _sillBar.onOpen = ^(NSInteger page) { [weakSelf openSillPanel:page]; };
            [host addSubview:_sillBar];
        }
    }
    NSUInteger tab = [[self tabModes] indexOfObject:@(_mode)];
    _control.selectedSegmentIndex = tab == NSNotFound ? UISegmentedControlNoSegment : (NSInteger)tab;
}

// Windows, Apps or Mac: a panel over the keyboard and trackpad until a choice is made or it is closed
- (void)openSillPanel:(NSInteger)page {
    SillSession *session = [_vc paneSillSession];
    if (session == nil) return;
    if (_sill != nil) { [_sill showWithPage:page]; return; }
    [_kb releaseAllKeys];
    _sill = [[SillControlsView alloc] initWithSession:session page:page];
    __weak CompanionPane *weakSelf = self;
    _sill.onClose = ^{ [weakSelf closeSillPanel]; };
    [_vc.view addSubview:_sill];
    [_vc.view setNeedsLayout];
    [_vc.view layoutIfNeeded];
    _sill.alpha = 0;
    [UIView animateWithDuration:0.18 animations:^{ self->_sill.alpha = 1; }];
}

- (void)closeSillPanel {
    SillControlsView *panel = _sill;
    _sill = nil;
    [UIView animateWithDuration:0.15 animations:^{ panel.alpha = 0; } completion:^(BOOL done) { [panel removeFromSuperview]; }];
    [_vc.view setNeedsLayout];
}

- (void)removeViews {
    [_kb releaseAllKeys];
    [_kb removeFromSuperview];
    [_trackpad removeFromSuperview];
    [_gamepad releaseAll];
    [_gamepad removeFromSuperview];
    [_deck removeFromSuperview];
    [_scInput releaseAll];
    _scInput = nil;
    [_instruments removeFromSuperview];
    [_zoom stop];
    [_zoom removeFromSuperview];
    [_prefs removeFromSuperview];
    [_sill removeFromSuperview];
    [_sillBar removeFromSuperview];
    [_sysKb removeFromSuperview];
    _sill = nil; _sillBar = nil; _sysKb = nil;
    _kb = nil; _trackpad = nil; _gamepad = nil; _deck = nil; _instruments = nil; _zoom = nil; _prefs = nil;
}

// The tabs on offer changed (the external screen came or went, or the phone was folded): build the
// bar again, and leave the full keyboard if it is no longer on offer.
- (void)refreshTabs {
    if ([[self tabModes] isEqualToArray:_tabsShown]) return;
    [_control removeFromSuperview];
    _control = nil;
    if (_mode == 12 && ![_vc paneFullKeyboardAvailable]) { [self removeViews]; _mode = 0; }
    else if (_kb != nil || _gamepad || _deck || _instruments || _zoom || _prefs || _sill || _sysKb) {
        // keep the chosen view; only the bar is new
        NSMutableArray *items = [NSMutableArray array];
        for (NSNumber *m in [self tabModes]) [items addObject:[SVGIcon imageNamed:TabIcon(m.integerValue) pointSize:26]];
        [self makeControl:items];
        NSUInteger tab = [[self tabModes] indexOfObject:@(_mode)];
        _control.selectedSegmentIndex = tab == NSNotFound ? UISegmentedControlNoSegment : (NSInteger)tab;
        [_vc.view setNeedsLayout];
        return;
    }
    [self install];
    [_vc.view setNeedsLayout];
}

- (void)remove {
    [self removeViews];
    [_control removeFromSuperview];
    _control = nil;
}

- (void)chooseMode:(NSInteger)mode {
    if (mode == _mode && (_kb || _gamepad || _deck || _instruments || _zoom || _prefs || _sill || _sysKb)) {
        if (_kb != nil && _sill != nil) [self closeSillPanel];   // the keyboard tab again closes the panel
        return;
    }
    [self removeViews];
    _mode = mode;
    [self install];
    [_vc.view setNeedsLayout];
}

- (void)controlChanged:(UISegmentedControl *)c {
    if (c.selectedSegmentIndex == UISegmentedControlNoSegment) return;
    [self chooseMode:[self tabModes][c.selectedSegmentIndex].integerValue];
    [_vc paneModeChosen:self];
}

- (void)layoutInRect:(CGRect)pane full:(CGRect)full bottom:(BOOL)bottom {
    StreamFrameViewController *vc = _vc;
    CGFloat px = pane.origin.x, top = pane.origin.y, w = pane.size.width;
    CGFloat bottomH = pane.size.height - (bottom && !gRot && !gHalf && CGRectGetMaxY(pane) >= full.size.height - 1 ? MIN(vc.view.safeAreaInsets.bottom, 8) : 0);
    // Slim bar at the top of the pane holds the mode switcher
    CGFloat barH = 38;
    [vc place:_control rect:[vc paneBarRect:CGRectMake(px + 8, top + 3, w - 16, 32)]];
    [vc.view bringSubviewToFront:_control];
    top += barH;
    bottomH -= barH;
    if (_mode == 6 && _gamepad != nil && _instruments != nil) {
        CGFloat side = floor(w * 0.26);
        [vc place:_instruments rect:CGRectMake(px + side, top, w - 2 * side, bottomH)];
        _gamepad.sideWidth = side;
        [vc place:_gamepad rect:CGRectMake(px, top, w, bottomH)];   // above the page; only its buttons take touches
        return;
    }
    UIView *alt = _prefs ?: _gamepad ?: _deck ?: _zoom ?: _instruments ?: (_kb == nil ? _sill : nil) ?: _sysKb;
    if (alt != nil) {
        [vc place:alt rect:CGRectMake(px, top, w, bottomH)];
        return;
    }
    // Keyboard on the left, trackpad on the right when there is room; else trackpad under
    CGFloat trackW = w >= 700 ? floor(w * 0.28) : w;
    BOOL side = w >= 700;
    CGFloat kbW = side ? w - trackW : w;
    CGFloat kbH = side ? bottomH : MIN(floor(bottomH * 0.6), 300);   // a tall pane gives the rest to the trackpad
    // A Mac's four buttons go in a column left of the trackpad, taken from its width
    CGFloat barW = _sillBar != nil ? 64 : 0;
    if (side && barW > 0) { kbW -= barW; trackW += barW; }
    [vc place:_kb rect:CGRectMake(px, top, kbW, kbH)];
    CGRect pad = side ? CGRectMake(px + kbW + 4, top + 3, trackW - 7, bottomH - 6)
                      : CGRectMake(px + 4, top + kbH + 3, w - 8, bottomH - kbH - 4);
    if (_sillBar != nil) {
        [vc place:_sillBar rect:CGRectMake(pad.origin.x, pad.origin.y, barW - 4, pad.size.height)];
        pad.origin.x += barW;
        pad.size.width -= barW;
    }
    [vc place:_trackpad rect:pad];
    if (_sill != nil) {
        [vc place:_sill rect:CGRectMake(px + 4, top + 3, w - 8, bottomH - 6)];
        [vc.view bringSubviewToFront:_sill];
    }
}
@end
#endif

#if !TARGET_OS_TV
@interface StreamFrameViewController () <AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate>
@end
#endif

#if !TARGET_OS_TV
// The copy of the stream on an external screen while the phone shows the stream too: a display layer
// fed the same frames (VideoDecoderRenderer's screen mirror), fitted to the screen with the video's
// own shape.
@interface ExternalMirrorView : UIView
@end

@implementation ExternalMirrorView
+ (Class)layerClass { return [AVSampleBufferDisplayLayer class]; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.blackColor;
        self.userInteractionEnabled = NO;
        ((AVSampleBufferDisplayLayer *)self.layer).videoGravity = AVLayerVideoGravityResizeAspect;
    }
    return self;
}
@end
#endif

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
#if !TARGET_OS_TV
    SillSession *_sillSession;
#endif
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    id _extRegistration;        // UISceneAccessoryRegistration (iOS 27+)
    BOOL _extAttached;          // the stream is on an external screen
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    // Where the stream was last placed on the phone, and how (0 plain, 1 turned a quarter, 2 upside
    // down). Kept per stream screen: a new screen's stream view starts at the storyboard's size.
    CGRect _placedStream;
    int _placedTurn;
    BOOL _presenting;           // the stream's own layer is given frames (VideoDecoderRenderer)
    UIView *_extMirror;         // the copy of the stream on the external screen, while the phone shows it too
#if !TARGET_OS_TV
    BOOL _laptopMode;
    CompanionPane *_bottomPane;   // below the stream (or the fold)
    CompanionPane *_topPane;      // where the stream was, while it is on an external screen
    BOOL _fullKeyboard;           // the full keyboard tab: one pane over the whole phone, in landscape
    BOOL _companionOnly;          // the stream is not shown on the phone: the companion has the screen
    BOOL _halfFolded;     // hinge partly open
    BOOL _manualLaptop;   // the toggle button, for phones without a hinge
    AVPictureInPictureController *_pip;
    BOOL _pipRestoring;
    NSTimer *_pipGuardTimer;
    UIButton *_laptopButton;
    UIButton *_lockButton;
    UIButton *_companionButton;   // hides and shows the stream
    UIButton *_extModeButton;     // with an external screen: the phone shows the stream too, or is the companion
    UIInterfaceOrientationMask _orientationLock;   // 0: turns freely
    // Half-folded: which portrait, read from gravity (UIKit's own guess misses one of the poses)
    CMMotionManager *_foldMotion;
    UIInterfaceOrientationMask _foldedPortrait;
    UIInterfaceOrientationMask _foldCandidate;
    int _foldVotes;
    BOOL _hasHinge;
#endif
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
    [self applyLaptopOrientation];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:ExternalDisplayChangedNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(syncExternalDisplay) name:ExternalDisplayChangedNotification object:nil];
    [self registerExternalDisplay];
    [self syncExternalDisplay];
#endif
}

#if !TARGET_OS_TV
// Put the stream on the external screen while there is one; take it back when it goes.
- (void)registerExternalDisplay {
#if defined(__IPHONE_27_0)
    // From iOS 27 the system no longer hands an app an external-display scene by itself (it mirrors
    // instead): the view controller has to ask for one while it is on screen.
    if (@available(iOS 27.0, *)) {
        if (_extRegistration != nil) return;
        UISceneConfiguration *cfg = [UISceneConfiguration new];
        cfg.delegateClass = [ExternalSceneDelegate class];
        UISceneAccessory *acc = [UISceneAccessory externalNonInteractiveSceneAccessoryWithConfiguration:cfg];
        _extRegistration = [self registerSceneAccessory:acc];
    }
#endif
}

// Two ways to use an external screen (ExternalDisplayPhoneShowsStreamKey, the Settings tab and the
// button by the eye): by default the stream moves there and the phone is the companion; or the
// phone keeps the stream, as with no screen, and the screen shows a copy of it.
- (void)syncExternalDisplay {
    UIView *host = ExternalDisplayHostView();
    UIView *sv = _scrollView != nil ? (UIView *)_scrollView : (UIView *)_streamView;
    if (sv == nil) return;
    BOOL phoneToo = [[NSUserDefaults standardUserDefaults] boolForKey:ExternalDisplayPhoneShowsStreamKey];
    BOOL move = host != nil && !phoneToo;
    BOOL copy = host != nil && phoneToo;
    if (move && sv.superview != host) {
        _extAttached = YES;
        [host addSubview:sv];            // the screen's own controller makes it fill the screen
        [host setNeedsLayout];
    } else if (!move && _extAttached) {
        _extAttached = NO;
        [self.view insertSubview:sv atIndex:0];
        [_topPane remove];
        _topPane = nil;
        _placedStream = CGRectNull;      // place it on the phone again
    }
    if (copy && _extMirror.superview != host) {
        [_extMirror removeFromSuperview];
        _extMirror = [[ExternalMirrorView alloc] initWithFrame:host.bounds];
        [host addSubview:_extMirror];
        [host setNeedsLayout];
        [VideoDecoderRenderer setScreenMirrorLayer:(AVSampleBufferDisplayLayer *)_extMirror.layer];
        if (_streamMan != nil) LiRequestIdrFrame();   // the copy starts from a full frame
    } else if (!copy && _extMirror != nil) {
        [VideoDecoderRenderer setScreenMirrorLayer:nil];
        [_extMirror removeFromSuperview];
        _extMirror = nil;
    }
    [self updateExtModeButton];
    [self fullKeyboardAvailabilityChanged];
    [self updateBottomHalf];
    [self.view setNeedsLayout];
}

- (void)toggleExternalDisplayMode {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:![d boolForKey:ExternalDisplayPhoneShowsStreamKey] forKey:ExternalDisplayPhoneShowsStreamKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:ExternalDisplayChangedNotification object:nil];
}

- (void)updateExtModeButton {
    if (_extModeButton == nil) return;
    BOOL screen = ExternalDisplayHostView() != nil;
    BOOL phoneToo = [[NSUserDefaults standardUserDefaults] boolForKey:ExternalDisplayPhoneShowsStreamKey];
    BOOL was = _extModeButton.hidden;
    _extModeButton.hidden = !screen;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
    UIImage *img = [UIImage systemImageNamed:(phoneToo ? @"rectangle.on.rectangle" : @"rectangle.split.1x2") withConfiguration:config];
    [_extModeButton setImage:img forState:UIControlStateNormal];
    [_extModeButton setTitle:(img == nil ? (phoneToo ? @"2" : @"1") : nil) forState:UIControlStateNormal];
    _extModeButton.tintColor = phoneToo ? [UIColor systemYellowColor] : [UIColor whiteColor];
    _extModeButton.alpha = phoneToo ? 0.9 : 0.55;
    _extModeButton.accessibilityLabel = phoneToo ? @"External screen: the phone shows the stream too. Tap to make the phone the companion"
                                                 : @"External screen: the phone is the companion. Tap to show the stream on the phone too";
    if (was != _extModeButton.hidden) [self.view setNeedsLayout];
}

- (void)updatePresenting {
    // The stream's own layer gets frames whenever the phone shows it or it's on the external screen
    BOOL present = ![self streamHiddenOnPhone];
    if (present == _presenting) return;
    _presenting = present;
    [VideoDecoderRenderer setPresenting:present];
    if (present && _streamMan != nil) LiRequestIdrFrame();   // the layer starts again from a full frame
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [ZoomView releaseHoldOnStream:_streamView];   // a held zoom does not outlive the stream
    if (self.isMovingFromParentViewController || self.navigationController == nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:ExternalDisplayChangedNotification object:nil];
        UIView *sv = _scrollView != nil ? (UIView *)_scrollView : (UIView *)_streamView;
        if (_extAttached) { [sv removeFromSuperview]; _extAttached = NO; }
        if (_extMirror != nil) {
            [VideoDecoderRenderer setScreenMirrorLayer:nil];
            [_extMirror removeFromSuperview];
            _extMirror = nil;
        }
#if defined(__IPHONE_27_0)
        if (@available(iOS 27.0, *)) {
            if (_extRegistration != nil) { [self unregisterSceneAccessory:_extRegistration]; _extRegistration = nil; }
        }
#endif
    }
}
#endif

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
#if !TARGET_OS_TV
    // Settings tab > Stream: start with the stream hidden and the companion on the whole screen
    _companionOnly = [[NSUserDefaults standardUserDefaults] boolForKey:@"CompanionOnlyAtStart"];
    _presenting = !_companionOnly;
    [VideoDecoderRenderer setPresenting:_presenting];
#endif
    _placedStream = CGRectNull;
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhite];
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped:)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    
    // Only a finger can swipe to end the stream, so dragging a mouse
    // along the edge of the screen won't end it
    _exitSwipeRecognizer.allowedTouchTypes = @[@(UITouchTypeDirect)];
    
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"Tip: Swipe from the left edge to disconnect from your PC"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
#if DEBUG && !TARGET_OS_TV
    // Simulator preview of the laptop layout without a host: launch with -laptopPreview
    BOOL laptopPreview = [[NSProcessInfo processInfo].arguments containsObject:@"-laptopPreview"];
    if (laptopPreview) {
        [_spinner stopAnimating];
        _stageLabel.text = @"(laptop view preview: no stream)";
        [_stageLabel sizeToFit];
        // A stand-in for the video: a display layer of the kind the decoder adds, coloured, so a
        // screenshot shows where the video is drawn and how big it is
        AVSampleBufferDisplayLayer *standIn = [[AVSampleBufferDisplayLayer alloc] init];
        standIn.backgroundColor = [UIColor colorWithRed:0.15 green:0.35 blue:0.75 alpha:1].CGColor;
        standIn.borderColor = [UIColor systemYellowColor].CGColor;
        standIn.borderWidth = 3;
        [_streamView.layer addSublayer:standIn];
        [_streamView setNeedsLayout];
        [self toggleLaptopMode];
        // -previewLandscape: held in landscape, for simulator screenshots
        if ([[NSProcessInfo processInfo].arguments containsObject:@"-previewLandscape"]) _orientationLock = UIInterfaceOrientationMaskLandscapeRight;
    }
    else
#endif
#if !TARGET_OS_TV
    if (self.streamConfig.sillMac != nil) {
        [self startSillSession];
    }
    else
#endif
    {
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
    }
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
}


// Put a view at a rect of the laptop layout. Normally that is the rect itself; when the interface
// is landscape but the fold runs up and down (the phone is held laptop-style while iOS keeps the
// screen landscape), the layout is drawn in a space a quarter turn round: its top is the
// interface's left edge.
- (void)place:(UIView *)v rect:(CGRect)r {
    v.transform = CGAffineTransformIdentity;
    if (gHalf && _laptopMode && !gRot) {
        CGSize S = self.view.bounds.size;
        v.bounds = CGRectMake(0, 0, r.size.width, r.size.height);
        v.center = CGPointMake(S.width - CGRectGetMidX(r), S.height - CGRectGetMidY(r));
        v.transform = CGAffineTransformMakeRotation(M_PI);
        return;
    }
    if (!(gRot && _laptopMode)) {
        v.frame = r;
        return;
    }
    CGFloat H = self.view.bounds.size.height;
    v.bounds = CGRectMake(0, 0, r.size.width, r.size.height);
    v.center = CGPointMake(CGRectGetMidY(r), H - CGRectGetMidX(r));
    v.transform = CGAffineTransformMakeRotation(-M_PI_2);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Our view can change size mid-stream (rotation, iPad multitasking, or
    // folding and unfolding a foldable like iPhone Duo), so keep the stream
    // filling it. The StreamView will adapt the video and on-screen controls.
    CGRect fullBounds = self.view.bounds;
    CGRect bounds = fullBounds;
#if !TARGET_OS_TV
    [self updateBottomHalf];
    [self layoutLaptopViewInBounds:fullBounds];
    if (_laptopMode) {
        // The stream takes the part of the screen before the fold; the companion the part after it
        CGRect streamRect, paneRect;
        [self laptopSplitOfBounds:fullBounds stream:&streamRect pane:&paneRect];
        bounds = streamRect;
    }
#endif
    BOOL rot = gRot && _laptopMode;
    BOOL hidden = NO;
#if !TARGET_OS_TV
    // Companion only: the stream keeps its size and place (and its resolution), it is just not shown
    hidden = [self streamHiddenOnPhone];
    (_scrollView != nil ? (UIView *)_scrollView : (UIView *)_streamView).hidden = hidden;
    [self updatePresenting];
#endif
    UIView *sv = _scrollView != nil ? (UIView *)_scrollView : (UIView *)_streamView;
    int turn = rot ? 1 : (gHalf && _laptopMode ? 2 : 0);
    if (hidden) {
        // not shown: left where it was, placed again when it comes back
    }
    else if (_extAttached) {
        // on the external screen, whose own controller keeps it filling that screen
        [sv.superview setNeedsLayout];
    }
    else if (!CGRectEqualToRect(_placedStream, bounds) || _placedTurn != turn
             || !CGSizeEqualToSize(sv.bounds.size, bounds.size) || !CGSizeEqualToSize(_streamView.bounds.size, bounds.size)) {
        // Placed again only when its place changed, or when it isn't the size it should be (a new
        // stream screen's view starts at the storyboard's size; the external screen resized it), so a
        // zoom in the scroll view isn't undone by every layout pass. The video layer follows the
        // stream view's bounds in -[StreamView layoutSubviews].
        _placedStream = bounds; _placedTurn = turn;
        if (_scrollView != nil) {
            [_scrollView setZoomScale:1.0f animated:NO];
            [self place:_scrollView rect:bounds];
            _streamView.frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
            _scrollView.contentSize = bounds.size;
        } else {
            [self place:_streamView rect:bounds];
        }
    }

#if !TARGET_OS_TV
    if (!hidden) [_sillSession setViewSize:(_extAttached && ExternalDisplayHostView() != nil) ? ExternalDisplayHostView().bounds.size : bounds.size];
#endif
    // the start-up labels belong to the stream: not over the companion's keys
    _stageLabel.alpha = _spinner.alpha = _tipLabel.alpha = hidden ? 0 : 1;
    _stageLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2);
    _spinner.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _tipLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height * 0.9);
    if (_overlayView != nil) {
        _overlayView.center = CGPointMake(bounds.size.width / 2, _overlayView.frame.size.height / 2);
    }
}

#if !TARGET_OS_TV
// Half-folded laptop view: stream on top, keyboard + trackpad below.
// Entered with the toggle button for now (posture detection comes later).
- (void)layoutLaptopViewInBounds:(CGRect)full {
    if (_laptopButton == nil) {
        _laptopButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_laptopButton setTitle:@"⌨︎" forState:UIControlStateNormal];
        _laptopButton.titleLabel.font = [UIFont systemFontOfSize:20];
        _laptopButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
        _laptopButton.tintColor = [UIColor whiteColor];
        _laptopButton.layer.cornerRadius = 16;
        [_laptopButton addTarget:self action:@selector(toggleLaptopMode) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:_laptopButton];
        _hasHinge = NO;
#if defined(__IPHONE_27_1)
        if (@available(iOS 27.1, *)) {
            [self observeHinge];
            _hasHinge = YES;
        }
#endif
    }
    // The manual toggle is only a fallback for devices without hinge detection;
    // on a foldable the laptop view comes and goes with the fold.
    _laptopButton.hidden = _hasHinge && ![[NSProcessInfo processInfo].arguments containsObject:@"-laptopPreview"];
    _laptopButton.frame = CGRectMake(full.size.width - 44 - self.view.safeAreaInsets.right, self.view.safeAreaInsets.top + 6, 36, 32);
    [self.view bringSubviewToFront:_laptopButton];
    if (_lockButton == nil) {
        _lockButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _lockButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
        _lockButton.layer.cornerRadius = 16;
        [_lockButton addTarget:self action:@selector(toggleOrientationLock) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:_lockButton];
        [self updateLockButton];
    }
    CGFloat lockX = full.size.width - 44 - self.view.safeAreaInsets.right - (_laptopButton.hidden ? 0 : 44);
    _lockButton.frame = CGRectMake(lockX, self.view.safeAreaInsets.top + 6, 36, 32);
    [self.view bringSubviewToFront:_lockButton];
    if (_companionButton == nil) {
        _companionButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _companionButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
        _companionButton.layer.cornerRadius = 16;
        [_companionButton addTarget:self action:@selector(toggleCompanionOnly) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:_companionButton];
        [self updateCompanionButton];
    }
    _companionButton.frame = CGRectMake(lockX - 44, self.view.safeAreaInsets.top + 6, 36, 32);
    [self.view bringSubviewToFront:_companionButton];
    if (_extModeButton == nil) {
        _extModeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _extModeButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
        _extModeButton.layer.cornerRadius = 16;
        _extModeButton.titleLabel.font = [UIFont boldSystemFontOfSize:15];
        [_extModeButton addTarget:self action:@selector(toggleExternalDisplayMode) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:_extModeButton];
        [self updateExtModeButton];
    }
    _extModeButton.frame = CGRectMake(lockX - 88, self.view.safeAreaInsets.top + 6, 36, 32);
    [self.view bringSubviewToFront:_extModeButton];

    if (!_laptopMode || _bottomPane == nil) {
        return;
    }
    CGRect streamRect, pane;
    [self laptopSplitOfBounds:full stream:&streamRect pane:&pane];
    [_bottomPane layoutInRect:pane full:full bottom:YES];
    BOOL wantTop = (_extAttached || _companionOnly) && !_fullKeyboard && ![self companionFillsPhone];
    if (!wantTop && _topPane != nil) { [_topPane remove]; _topPane = nil; }
    if (wantTop) {
        // the stream's own place above the fold holds a second pane while the stream is elsewhere (or hidden)
        if (_topPane == nil) {
            NSInteger topMode = [self paneIsSill] ? 10 : ([CompanionPane mode:4 conflictsWith:_bottomPane.mode] ? 8 : 4);
            _topPane = [[CompanionPane alloc] initWithController:self mode:topMode];
            [_topPane install];
        }
        [_topPane layoutInRect:streamRect full:full bottom:NO];
    }
}

// Where the stream and the companion go. The fold's own frame (a division region, iOS 27.1) says
// which way the hinge runs and where: a horizontal fold (laptop pose) puts the stream above it and
// the companion below; a vertical one (book pose) puts the stream on the left, the companion on the
// right. Nothing interactive sits on the fold. Without a fold: top half and bottom half.
- (void)laptopSplitOfBounds:(CGRect)full stream:(CGRect *)stream pane:(CGRect *)pane {
    gRot = NO;
    gHalf = 0; // no 180 flip: the screen itself is upside-down portrait
    if (_fullKeyboard || [self companionFillsPhone]) {
        // the stream is on the external screen (or hidden) and one pane has the whole phone, inside the safe area
        UIEdgeInsets in = self.view.safeAreaInsets;
        *stream = CGRectZero;
        *pane = CGRectMake(in.left, in.top, full.size.width - in.left - in.right, full.size.height - in.top);
        return;
    }
    CGFloat half = floor(full.size.height / 2);
    *stream = CGRectMake(0, 0, full.size.width, half);
    *pane = CGRectMake(0, half, full.size.width, full.size.height - half);
#if defined(__IPHONE_27_1)
    if (@available(iOS 27.1, *)) {
        for (UIViewReservedRegion *r in [self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind options:UIViewReservedRegionQueryOptionsIncludeInactive]) {
            CGRect f = r.frame;
            if (CGRectIsEmpty(f)) continue;
            if (f.size.width >= f.size.height) {
                if (gHalf) {
                    CGFloat H = full.size.height;
                    *stream = CGRectMake(0, 0, full.size.width, floor(H - CGRectGetMaxY(f)));
                    *pane = CGRectMake(0, ceil(H - f.origin.y), full.size.width, H - ceil(H - f.origin.y));
                } else {
                    *stream = CGRectMake(0, 0, full.size.width, floor(f.origin.y));
                    *pane = CGRectMake(0, ceil(CGRectGetMaxY(f)), full.size.width, full.size.height - ceil(CGRectGetMaxY(f)));
                }
            } else {
                // Fold runs up and down in the interface: lay out in the turned space, stream first
                gRot = YES;
                CGFloat cw = full.size.height, ch = full.size.width;
                *stream = CGRectMake(0, 0, cw, floor(f.origin.x));
                *pane = CGRectMake(0, ceil(CGRectGetMaxX(f)), cw, ch - ceil(CGRectGetMaxX(f)));
            }
            break;
        }
    }
#endif
}

// A pane chose a mode: if the other pane has something that can only be in one place, move it on.
- (void)paneModeChosen:(CompanionPane *)pane {
    if (pane.mode == 12) {
        // the full keyboard takes the whole phone: it lives in the bottom pane, and the top one goes
        if (pane == _topPane) [_bottomPane chooseMode:12];
        [_topPane remove]; _topPane = nil;
        [self setFullKeyboard:YES];
        return;
    }
    if (_fullKeyboard && pane == _bottomPane) [self setFullKeyboard:NO];   // the top pane comes back at the next layout
    CompanionPane *other = pane == _bottomPane ? _topPane : _bottomPane;
    if (other != nil && [CompanionPane mode:pane.mode conflictsWith:other.mode]) {
        [other chooseMode:pane.mode == 4 ? 8 : 4];
    }
    [self.view setNeedsLayout];
}

- (ControllerSupport *)paneControllerSupport { return _controllerSupport; }
- (StreamView *)paneStreamView { return _streamView; }
- (NSString *)paneHost { return self.streamConfig.host; }
- (SillSession *)paneSillSession { return _sillSession; }
- (BOOL)paneIsSill { return self.streamConfig.sillMac != nil; }
- (BOOL)paneFullKeyboardAvailable { return _extAttached && !_halfFolded; }

// The floating buttons (lock, show/hide stream, laptop) sit at the top right: a pane's tab bar up
// there stops short of them
- (CGRect)paneBarRect:(CGRect)r {
    if (gRot && _laptopMode) return r;   // drawn turned: the bar is along a side, clear of the buttons
    UIButton *buttons[] = { _extModeButton, _companionButton, _lockButton, _laptopButton };
    for (int i = 0; i < 4; i++) {
        UIButton *b = buttons[i];
        if (b == nil || b.hidden || !CGRectIntersectsRect(CGRectInset(b.frame, 0, -2), r)) continue;
        r.size.width = MAX(0, MIN(r.size.width, CGRectGetMinX(b.frame) - 6 - r.origin.x));
    }
    return r;
}

// Companion only: the stream stays connected (keys, gamepad and pages still go through it) but the
// phone doesn't show it. Unfolded, one pane takes the whole screen; half folded, a pane goes on each
// side of the fold, as when the stream is on an external screen. An external screen keeps showing it
// (the stream itself, or the copy of it when the phone shows the stream too).
- (BOOL)streamHiddenOnPhone { return _companionOnly && !_extAttached && _laptopMode; }
- (BOOL)companionFillsPhone { return _companionOnly && !_halfFolded; }

- (void)toggleCompanionOnly {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self setCompanionOnly:!_companionOnly];
}

- (void)setCompanionOnly:(BOOL)on {
    if (on == _companionOnly) return;
    _companionOnly = on;
    Log(LOG_I, @"Companion only: %@", on ? @"the stream is hidden" : @"the stream is shown");
    _pip.canStartPictureInPictureAutomaticallyFromInline = !on;   // nothing to show in a picture
    [self updateCompanionButton];
    [self updateBottomHalf];
    [self updatePresenting];   // not while it's on an external screen, which keeps showing it
    [self.view setNeedsLayout];
}

- (void)updateCompanionButton {
    BOOL on = _companionOnly;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    [_companionButton setImage:[UIImage systemImageNamed:(on ? @"eye" : @"eye.slash") withConfiguration:config] forState:UIControlStateNormal];
    _companionButton.tintColor = on ? [UIColor systemYellowColor] : [UIColor whiteColor];
    _companionButton.alpha = on ? 0.9 : 0.55;
    _companionButton.accessibilityLabel = on ? @"Show the stream" : @"Hide the stream (companion only)";
}

- (void)setFullKeyboard:(BOOL)on {
    if (on == _fullKeyboard) return;
    _fullKeyboard = on;
    [self applyLaptopOrientation];
    [self.view setNeedsLayout];
}

// The external screen came or went, or the fold changed: offer the full keyboard tab only when it fits
- (void)fullKeyboardAvailabilityChanged {
    if (_fullKeyboard && ![self paneFullKeyboardAvailable]) {
        [_bottomPane chooseMode:0];
        [self setFullKeyboard:NO];
    }
    [_bottomPane refreshTabs];
    [_topPane refreshTabs];
}

- (void)toggleLaptopMode {
    _manualLaptop = !_manualLaptop;
    [self updateBottomHalf];
}

// The bottom half (companion) shows whenever there is one: the hinge is part way open, the screen
// is portrait, or the manual button is on.
- (void)updateBottomHalf {
    BOOL portrait = self.view.bounds.size.height > self.view.bounds.size.width;
    [self setLaptopMode:_halfFolded || portrait || _manualLaptop || _extAttached || _companionOnly];
}

- (void)setHalfFolded:(BOOL)folded {
    if (folded == _halfFolded) return;
    _halfFolded = folded;
    // A lock belongs to the pose it was set in
    _orientationLock = 0;
    [self updateLockButton];
    _foldVotes = 0;
    _foldCandidate = 0;
    [self watchFoldGravity:folded];
    [self fullKeyboardAvailabilityChanged];
    [self applyLaptopOrientation];
    [self updateBottomHalf];
}

- (void)setLaptopMode:(BOOL)on {
    if (on == _laptopMode) {
        return;
    }
    _laptopMode = on;
    if (_laptopMode) {
        _bottomPane = [[CompanionPane alloc] initWithController:self mode:0];
        [_bottomPane install];
    }
    else {
        [_bottomPane remove]; _bottomPane = nil;
        [_topPane remove]; _topPane = nil;
    }
    [_streamView setOnScreenControlsSuppressed:_laptopMode];
    [self.view setNeedsLayout];
}

// Half-folded: either portrait, so the fold runs across. Otherwise any way round; in portrait the
// companion goes below the stream. The lock button holds whichever way it is now.
- (UIInterfaceOrientationMask)allowedOrientations {
    if (_fullKeyboard) return UIInterfaceOrientationMaskLandscape;
    if (_orientationLock != 0) return _orientationLock;
    if (_halfFolded) return _foldedPortrait != 0 ? _foldedPortrait : UIInterfaceOrientationMaskPortraitUpsideDown;
    return UIInterfaceOrientationMaskAll;
}

// Half-folded, iOS reads the pose from one half's sensor, and in the usual laptop pose that half
// lies flat: it then reports face-up and never turns the screen round. So pick the portrait from
// gravity: the half with the sensor upright and its top edge up means plain portrait; anything else
// (that half flat, or upright the other way up) means upside-down. Held for ~0.6 s before it turns.
- (void)watchFoldGravity:(BOOL)on {
    if (!on) {
        [_foldMotion stopDeviceMotionUpdates];
        _foldMotion = nil;
        return;
    }
    if (_foldMotion != nil) return;
    _foldMotion = [[CMMotionManager alloc] init];
    if (!_foldMotion.deviceMotionAvailable) { _foldMotion = nil; return; }
    _foldMotion.deviceMotionUpdateInterval = 0.2;
    __weak typeof(self) weakSelf = self;
    [_foldMotion startDeviceMotionUpdatesToQueue:[NSOperationQueue mainQueue] withHandler:^(CMDeviceMotion *motion, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (strongSelf == nil || motion == nil) return;
        [strongSelf foldGravity:motion.gravity];
    }];
}

- (void)foldGravity:(CMAcceleration)g {
    if (!_halfFolded || _orientationLock != 0) return;
    UIInterfaceOrientationMask want;
    if (g.y < -0.5) want = UIInterfaceOrientationMaskPortrait;
    else if (g.y > 0.5 || fabs(g.z) > 0.75) want = UIInterfaceOrientationMaskPortraitUpsideDown;
    else return;   // in between: keep what it is
    if (want != _foldCandidate) { _foldCandidate = want; _foldVotes = 0; }
    if (++_foldVotes < 3 || want == [self allowedOrientations]) return;
    Log(LOG_I, @"Half-folded: gravity (%.2f, %.2f, %.2f) turns to %@", g.x, g.y, g.z, want == UIInterfaceOrientationMaskPortrait ? @"portrait" : @"upside-down portrait");
    _foldedPortrait = want;
    [self applyLaptopOrientation];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return [self allowedOrientations];
}

- (void)toggleOrientationLock {
    if (_orientationLock != 0) {
        _orientationLock = 0;
    } else {
        UIInterfaceOrientation o = self.view.window.windowScene.interfaceOrientation;
        if (o == UIInterfaceOrientationUnknown) return;
        _orientationLock = (UIInterfaceOrientationMask)(1 << o);
    }
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self updateLockButton];
    [self applyLaptopOrientation];
}

- (void)updateLockButton {
    BOOL locked = _orientationLock != 0;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    [_lockButton setImage:[UIImage systemImageNamed:(locked ? @"lock.rotation" : @"lock.rotation.open") withConfiguration:config] forState:UIControlStateNormal];
    _lockButton.tintColor = locked ? [UIColor systemYellowColor] : [UIColor whiteColor];
    _lockButton.alpha = locked ? 0.9 : 0.55;
    _lockButton.accessibilityLabel = locked ? @"Unlock rotation" : @"Lock rotation";
}

- (void)applyLaptopOrientation {
    [self applyLaptopOrientationAttempt:0];
}

// The hinge can report before this screen is the top of the navigation stack, and UIKit then
// answers the request with the previous screen's orientations ("None of the requested orientations
// are supported"). So ask again a moment later, a few times.
// iOS rotates the Duo's inner display to landscape when the phone is turned, even though this screen
// only allows upside-down portrait. After any rotation in the half-folded pose, ask for it again.
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        typeof(self) strongSelf = weakSelf;
        if (strongSelf == nil) return;
        UIInterfaceOrientation o = strongSelf.view.window.windowScene.interfaceOrientation;
        if (o != UIInterfaceOrientationUnknown && ([strongSelf allowedOrientations] & (1 << o)) == 0) {
            [strongSelf applyLaptopOrientation];
        }
    }];
}

- (void)applyLaptopOrientationAttempt:(int)attempt {
    ((AppDelegate*)[UIApplication sharedApplication].delegate).allowPortrait = YES;
    UIWindowScene *scene = self.view.window.windowScene;
    if (scene == nil) {
        if (attempt < 8) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self applyLaptopOrientationAttempt:attempt + 1];
            });
        }
        return;
    }
    UIInterfaceOrientationMask mask = [self allowedOrientations];
    [self setNeedsUpdateOfSupportedInterfaceOrientations];
    [self.navigationController setNeedsUpdateOfSupportedInterfaceOrientations];
    [self.view.window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask] errorHandler:^(NSError *error) {
            Log(LOG_W, @"Orientation change failed: %@", error);
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (strongSelf == nil || attempt >= 8) return;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [strongSelf applyLaptopOrientationAttempt:attempt + 1];
                });
            });
        }];
    });
}

#if defined(__IPHONE_27_1)
// Half-folded (hinge partially open) turns the laptop view on; fully open or
// closed turns it off. The button still works as a manual override until the
// next hinge change.
- (void)observeHinge API_AVAILABLE(ios(27.1)) {
    __weak typeof(self) weakSelf = self;
    UIHingeInteraction *hingeInteraction = [[UIHingeInteraction alloc] initWithUpdateHandler:^(UIHingeInteraction *interaction, UIHingeInteractionUpdate *update) {
        UIHinge *hinge = update.hinge;
        if (hinge == nil) {
            return;
        }
        [weakSelf setHalfFolded:hinge.status == UIHingeStatusPartiallyOpen];
    }];
    [self.view addInteraction:hingeInteraction];
}
#endif
#endif

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        [_controllerSupport cleanup];
#if !TARGET_OS_TV
        [self stopPictureInPicture];
#endif
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
#if !TARGET_OS_TV
        SillInputSetSession(nil);
        [LaptopKeyboardView setMacLabels:NO];
        [_sillSession stop];
        _sillSession = nil;
#endif
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
#if !TARGET_OS_TV
    [self stopPictureInPicture];
    [self watchFoldGravity:NO];
    ((AppDelegate*)[UIApplication sharedApplication].delegate).allowPortrait = NO;
#endif
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
#if !TARGET_OS_TV
    if (_pip.isPictureInPictureActive) return;
#endif
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    [_pipGuardTimer invalidate];
    _pipGuardTimer = nil;
#endif
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
#if !TARGET_OS_TV
    if (_pip != nil && (_pip.isPictureInPictureActive || _pip.isPictureInPicturePossible)) {
        // Picture in picture keeps the stream going; if it does not start, end the stream shortly
        Log(LOG_I, @"Keeping the stream for picture in picture");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
        if (!_pip.isPictureInPictureActive) {
            [_pipGuardTimer invalidate];
            _pipGuardTimer = [NSTimer scheduledTimerWithTimeInterval:4 target:self selector:@selector(pipGuardExpired:) userInfo:nil repeats:NO];
        }
        return;
    }
#endif
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [self returnToMainFrame];
}

#if !TARGET_OS_TV
- (void)edgeSwiped:(UIScreenEdgePanGestureRecognizer*)gesture {
    // Wait for a deliberate swipe, so a tap or short drag near the edge of
    // the screen (like on a dock at the side of the host's desktop) doesn't
    // end the stream
    if (gesture.state != UIGestureRecognizerStateEnded ||
        [gesture translationInView:self.view].x < MIN_EXIT_SWIPE_DISTANCE) {
        return;
    }
    
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}
#endif

#if !TARGET_OS_TV
// A Sill Mac: its session draws into the StreamView itself (Limelight/Sill/SillSession.swift)
- (void)startSillSession {
    __weak StreamFrameViewController *weakSelf = self;
    _sillSession = [[SillSession alloc] initWithMacName:self.streamConfig.sillMac view:_streamView];
    _sillSession.mirrorLayers = ^NSArray<AVSampleBufferDisplayLayer *> * { return [VideoDecoderRenderer mirrorLayers]; };
    SillInputSetSession(_sillSession);
    [LaptopKeyboardView setMacLabels:YES];
    _sillSession.onStarted = ^{
        StreamFrameViewController *me = weakSelf;
        if (me == nil) return;
        me->_stageLabel.hidden = YES;
        me->_tipLabel.hidden = YES;
    };
    _sillSession.onVideoSize = ^(NSInteger width, NSInteger height) {
        StreamFrameViewController *me = weakSelf;
        if (me == nil) return;
        me.streamConfig.width = (int)width;
        me.streamConfig.height = (int)height;
        [me->_streamView setVideoWidth:(int)width height:(int)height];
    };
    _sillSession.onFirstFrame = ^{
        [weakSelf videoContentShown];
    };
    _sillSession.onEnded = ^(NSString *why) {
        StreamFrameViewController *me = weakSelf;
        if (me == nil) return;
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Connection Ended" message:why preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [weakSelf returnToMainFrame];
        }]];
        [me presentViewController:alert animated:YES completion:nil];
    };
    [_stageLabel setText:[NSString stringWithFormat:@"Connecting to %@...", self.streamConfig.sillMac]];
    [_stageLabel sizeToFit];
    [_sillSession start];
}
#endif

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Connection Error";
                    message = @"No video received from host.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connection Error";
                    message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Connection Error";
                    message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Connection Error";
                    message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connection Terminated";
                    message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
#if !TARGET_OS_TV
    dispatch_async(dispatch_get_main_queue(), ^{
        [self setupPictureInPicture];
    });
#endif
}

#if !TARGET_OS_TV
// Picture in picture keeps the stream (and the connection) alive when the app is switched away from:
// it starts by itself when the app goes to the background, and the stream ends when the picture is
// closed. Returning to the app puts the picture back in the stream screen.
- (void)setupPictureInPicture {
    if (_pip != nil || ![AVPictureInPictureController isPictureInPictureSupported]) return;
    CALayer *layer = [_streamView videoDisplayLayer];
    if (![layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) return;
    AVPictureInPictureControllerContentSource *source = [[AVPictureInPictureControllerContentSource alloc] initWithSampleBufferDisplayLayer:(AVSampleBufferDisplayLayer *)layer playbackDelegate:self];
    _pip = [[AVPictureInPictureController alloc] initWithContentSource:source];
    _pip.delegate = self;
    _pip.canStartPictureInPictureAutomaticallyFromInline = !_companionOnly;
    _pip.requiresLinearPlayback = YES;
    Log(LOG_I, @"Picture in picture ready");
}

- (void)stopPictureInPicture {
    [_pipGuardTimer invalidate];
    _pipGuardTimer = nil;
    if (_pip.isPictureInPictureActive) [_pip stopPictureInPicture];
    _pip = nil;
}

- (void)pipGuardExpired:(NSTimer *)t {
    _pipGuardTimer = nil;
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground && !_pip.isPictureInPictureActive) {
        Log(LOG_I, @"Picture in picture did not start; ending the stream");
        [self returnToMainFrame];
    }
}

// AVPictureInPictureSampleBufferPlaybackDelegate (a live stream: no pausing or seeking)
- (void)pictureInPictureController:(AVPictureInPictureController *)c setPlaying:(BOOL)playing { }
- (CMTimeRange)pictureInPictureControllerTimeRangeForPlayback:(AVPictureInPictureController *)c {
    return CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity);
}
- (BOOL)pictureInPictureControllerIsPlaybackPaused:(AVPictureInPictureController *)c { return NO; }
- (void)pictureInPictureController:(AVPictureInPictureController *)c didTransitionToRenderSize:(CMVideoDimensions)newRenderSize { }
- (void)pictureInPictureController:(AVPictureInPictureController *)c skipByInterval:(CMTime)skipInterval completionHandler:(void (^)(void))completionHandler { completionHandler(); }

// AVPictureInPictureControllerDelegate
- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)c {
    Log(LOG_I, @"Picture in picture started");
    [_pipGuardTimer invalidate];
    _pipGuardTimer = nil;
}
- (void)pictureInPictureController:(AVPictureInPictureController *)c failedToStartPictureInPictureWithError:(NSError *)error {
    Log(LOG_W, @"Picture in picture failed to start: %@", error);
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) [self returnToMainFrame];
}
- (void)pictureInPictureController:(AVPictureInPictureController *)c restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completionHandler {
    _pipRestoring = YES;
    completionHandler(YES);
}
- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)c {
    Log(LOG_I, @"Picture in picture stopped");
    if (_pipRestoring) { _pipRestoring = NO; return; }
    // Closed with its X while we are in the background: that ends the stream
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) [self returnToMainFrame];
}
#endif

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

#if defined(__IPHONE_27_1) && !TARGET_OS_TV
- (UIVerticalBarBehavior)preferredVerticalBarBehavior API_AVAILABLE(ios(27.1)) {
    // The stream is fullscreen video, so keep the vertical bar on
    // displays like the inner display of iPhone Duo out of the way
    return UIVerticalBarBehaviorDisabled;
}
#endif

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

@end
