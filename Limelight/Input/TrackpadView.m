//  TrackpadView.m

#import "TrackpadView.h"
#import "Limelight.h"
#import "SillInputHook.h"

static const CGFloat TAP_MAX_DISTANCE = 10;       // points
static const NSTimeInterval TAP_MAX_TIME = 0.25;  // seconds
static const CGFloat POINTER_SPEED = 1.6;
static const CGFloat SCROLL_SCALE = 3.0;

@implementation TrackpadView {
    CGPoint _lastPoint;
    CGPoint _startPoint;
    NSTimeInterval _startTime;
    NSTimeInterval _lastTapTime;
    NSUInteger _maxTouches;
    BOOL _moved;
    BOOL _dragging;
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
    return CGPointMake(x / touches.count, y / touches.count);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *all = event.allTouches;
    if (all.count == touches.count) {   // first finger(s) down
        _moved = NO;
        _maxTouches = all.count;
        _startTime = event.timestamp;
        _startPoint = [self centroid:all];
        // Second tap shortly after a tap starts a drag
        if (all.count == 1 && event.timestamp - _lastTapTime < 0.4) {
            _dragging = YES;
            LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
        }
    } else if (all.count > _maxTouches) {
        _maxTouches = all.count;
    }
    _lastPoint = [self centroid:all];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    NSSet<UITouch *> *all = event.allTouches;
    CGPoint p = [self centroid:all];
    CGFloat dx = p.x - _lastPoint.x, dy = p.y - _lastPoint.y;
    _lastPoint = p;
    if (hypot(p.x - _startPoint.x, p.y - _startPoint.y) > TAP_MAX_DISTANCE) _moved = YES;
    if (all.count == 2) {
        // Natural scrolling is the host's setting; match the finger direction
        LiSendHighResScrollEvent((short)(dy * SCROLL_SCALE));
        LiSendHighResHScrollEvent((short)(-dx * SCROLL_SCALE));
    } else if (all.count == 1) {
        LiSendMouseMoveEvent((short)lroundf(dx * POINTER_SPEED), (short)lroundf(dy * POINTER_SPEED));
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    // Last finger lifting ends the gesture
    NSMutableSet<UITouch *> *remaining = [event.allTouches mutableCopy];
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
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_dragging) { LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT); _dragging = NO; }
    _maxTouches = 0;
}

@end
