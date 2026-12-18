//  TrackpadView.m
//
//  One finger moves the pointer, two scroll; taps click (one left, two right, three middle); a tap then
//  a drag drags. Three or more fingers make a gesture, decided when the first finger lifts (as Sill's
//  own app does): a swipe up, down, left or right, or a pinch or spread. A Sill Mac that takes gestures
//  gets them by name (kind 28: Mission Control, App Exposé, Spaces, Apps, Show Desktop); any other host
//  gets the matching shortcut (Windows: Win+Tab, Win+D, Ctrl+Win+arrows; an older Sill: Ctrl+arrows).

#import "TrackpadView.h"
#import "Limelight.h"
#import "SillInputHook.h"

static const CGFloat TAP_MAX_DISTANCE = 10;       // points
static const NSTimeInterval TAP_MAX_TIME = 0.25;  // seconds
static const CGFloat POINTER_SPEED = 1.6;
static const CGFloat SCROLL_SCALE = 3.0;

// Sill's tunables (docs/trackpad-gestures-plan.md)
static const CGFloat SWIPE_DISTANCE = 40;   // points the fingers' centre travels
static const CGFloat FLICK_DISTANCE = 20;   // ... or this far, fast
static const CGFloat FLICK_SPEED = 500;     // points per second
static const CGFloat AXIS_RATIO = 1.3;      // the main axis beats the other by this much
static const CGFloat PINCH_RATIO = 0.25;    // change in the fingers' spread

@implementation TrackpadView {
    CGPoint _lastPoint;
    CGPoint _startPoint;
    NSTimeInterval _startTime;
    NSTimeInterval _lastTapTime;
    NSUInteger _maxTouches;
    BOOL _moved;
    BOOL _dragging;
    // Three-finger gestures: where the fingers were when the gesture's count was reached
    BOOL _gesture;          // this stroke had 3+ fingers: no pointer, scroll or click
    BOOL _decided;          // at most one gesture per stroke
    CGPoint _gestureCentre;
    CGFloat _gestureSpread;
    NSTimeInterval _gestureTime;
    NSUInteger _gestureFingers;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
    self.layer.cornerRadius = 8;
    return self;
}

- (CGPoint)centroid:(NSSet<UITouch *> *)touches {
    CGFloat x = 0, y = 0;
    for (UITouch *t in touches) { CGPoint p = [t locationInView:self]; x += p.x; y += p.y; }
    return CGPointMake(x / MAX(1, touches.count), y / MAX(1, touches.count));
}

/// Mean distance of the fingers from their centre.
- (CGFloat)spread:(NSSet<UITouch *> *)touches around:(CGPoint)c {
    CGFloat d = 0;
    for (UITouch *t in touches) { CGPoint p = [t locationInView:self]; d += hypot(p.x - c.x, p.y - c.y); }
    return d / MAX(1, touches.count);
}

/// The touches on this view now (not the whole window's).
- (NSSet<UITouch *> *)mine:(UIEvent *)event {
    return [event touchesForView:self] ?: [NSSet set];
}

- (void)armGesture:(NSSet<UITouch *> *)all at:(NSTimeInterval)time {
    _gesture = YES;
    _gestureFingers = all.count;
    _gestureCentre = [self centroid:all];
    _gestureSpread = [self spread:all around:_gestureCentre];
    _gestureTime = time;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *all = [self mine:event];
    if (all.count == touches.count) {   // first finger(s) down
        _moved = NO;
        _maxTouches = all.count;
        _startTime = event.timestamp;
        _startPoint = [self centroid:all];
        _gesture = NO;
        _decided = NO;
        // Second tap shortly after a tap starts a drag
        if (all.count == 1 && event.timestamp - _lastTapTime < 0.4) {
            _dragging = YES;
            LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
        }
    } else if (all.count > _maxTouches) {
        _maxTouches = all.count;
    }
    // Three fingers or more: a gesture, measured from when the last finger came down
    if (all.count >= 3 && !_decided && !_dragging) [self armGesture:all at:event.timestamp];
    _lastPoint = [self centroid:all];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *all = [self mine:event];
    CGPoint p = [self centroid:all];
    CGFloat dx = p.x - _lastPoint.x, dy = p.y - _lastPoint.y;
    _lastPoint = p;
    if (hypot(p.x - _startPoint.x, p.y - _startPoint.y) > TAP_MAX_DISTANCE) _moved = YES;
    if (_gesture) return;
    if (all.count == 2) {
        // Natural scrolling is the host's setting; match the finger direction
        LiSendHighResScrollEvent((short)(dy * SCROLL_SCALE));
        LiSendHighResHScrollEvent((short)(-dx * SCROLL_SCALE));
    } else if (all.count == 1) {
        LiSendMouseMoveEvent((short)lroundf(dx * POINTER_SPEED), (short)lroundf(dy * POINTER_SPEED));
    }
}

/// At the first lift: which gesture the fingers made since they were all down, or nil.
- (NSString *)gestureFor:(NSSet<UITouch *> *)all at:(NSTimeInterval)time {
    CGPoint c = [self centroid:all];
    CGFloat dx = c.x - _gestureCentre.x, dy = c.y - _gestureCentre.y;
    CGFloat ax = fabs(dx), ay = fabs(dy), dist = MAX(ax, ay);
    CGFloat speed = dist / MAX(0.01, time - _gestureTime);
    if (dist >= SWIPE_DISTANCE || (dist >= FLICK_DISTANCE && speed >= FLICK_SPEED)) {
        if (ay >= ax * AXIS_RATIO) return dy < 0 ? @"swipeUp" : @"swipeDown";
        if (ax >= ay * AXIS_RATIO) return dx < 0 ? @"swipeLeft" : @"swipeRight";
    }
    if (_gestureSpread > 1) {
        CGFloat change = ([self spread:all around:c] - _gestureSpread) / _gestureSpread;
        if (change <= -PINCH_RATIO) return @"pinch";
        if (change >= PINCH_RATIO) return @"spread";
    }
    return nil;
}

static dispatch_queue_t ShortcutQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("trackpad.shortcut", DISPATCH_QUEUE_SERIAL); });
    return q;
}

/// Holds the modifier keys, taps the key, lets go.
static void SendShortcut(NSArray<NSNumber *> *mods, short key) {
    dispatch_async(ShortcutQueue(), ^{
        char flags = 0;
        for (NSNumber *m in mods) {
            short vk = m.shortValue;
            flags |= (vk == 0xA2 ? MODIFIER_CTRL : vk == 0x5B ? MODIFIER_META : vk == 0xA4 ? MODIFIER_ALT : MODIFIER_SHIFT);
            LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, flags);
            usleep(15 * 1000);
        }
        LiSendKeyboardEvent(key, KEY_ACTION_DOWN, flags);
        usleep(30 * 1000);
        LiSendKeyboardEvent(key, KEY_ACTION_UP, flags);
        for (NSNumber *m in mods.reverseObjectEnumerator) {
            usleep(15 * 1000);
            LiSendKeyboardEvent(m.shortValue, KEY_ACTION_UP, 0);
        }
    });
}

- (void)sendGesture:(NSString *)name fingers:(NSUInteger)fingers {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    if (SillSendGesture(name.UTF8String, (int)fingers)) return;
    const short CTRL = 0xA2, WIN = 0x5B;
    if (SillInputIsSill()) {
        // An older Sill: the Mac's own shortcuts (Ctrl+arrows; pinch and spread have none by default)
        if ([name isEqualToString:@"swipeUp"]) SendShortcut(@[@(CTRL)], 0x26);
        else if ([name isEqualToString:@"swipeDown"]) SendShortcut(@[@(CTRL)], 0x28);
        else if ([name isEqualToString:@"swipeLeft"]) SendShortcut(@[@(CTRL)], 0x27);   // the Space to the right
        else if ([name isEqualToString:@"swipeRight"]) SendShortcut(@[@(CTRL)], 0x25);
        return;
    }
    // Windows, as its precision touchpad does
    if ([name isEqualToString:@"swipeUp"] || [name isEqualToString:@"pinch"]) SendShortcut(@[@(WIN)], 0x09);        // Task View
    else if ([name isEqualToString:@"swipeDown"] || [name isEqualToString:@"spread"]) SendShortcut(@[@(WIN)], 0x44); // the desktop
    else if ([name isEqualToString:@"swipeLeft"]) SendShortcut(@[@(CTRL), @(WIN)], 0x27);    // next desktop
    else if ([name isEqualToString:@"swipeRight"]) SendShortcut(@[@(CTRL), @(WIN)], 0x25);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *all = [self mine:event];
    if (_gesture && !_decided) {
        // The first finger lifting decides the gesture, measured with every finger still counted
        _decided = YES;
        NSString *name = [self gestureFor:all at:event.timestamp];
        if (name) {
            _moved = YES;   // no middle click as well
            [self sendGesture:name fingers:_gestureFingers];
        }
    }

    // Last finger lifting ends the stroke
    NSMutableSet<UITouch *> *remaining = [all mutableCopy];
    for (UITouch *t in touches) {
        if (t.phase == UITouchPhaseEnded || t.phase == UITouchPhaseCancelled) [remaining removeObject:t];
    }
    if (remaining.count > 0) { _lastPoint = [self centroid:remaining]; return; }

    BOOL quick = event.timestamp - _startTime < TAP_MAX_TIME;
    if (_dragging) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
        _dragging = NO;
        _lastTapTime = 0;
    } else if (!_moved && quick) {
        int button = _maxTouches >= 3 ? BUTTON_MIDDLE : (_maxTouches == 2 ? BUTTON_RIGHT : BUTTON_LEFT);
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button);
        _lastTapTime = _maxTouches == 1 ? event.timestamp : 0;
    }
    _maxTouches = 0;
    _gesture = NO;
    _decided = NO;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_dragging) { LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT); _dragging = NO; }
    _maxTouches = 0;
    _gesture = NO;
    _decided = NO;
}

@end
