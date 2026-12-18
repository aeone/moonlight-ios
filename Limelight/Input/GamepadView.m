//  GamepadView.m

#import "GamepadView.h"
#import "ControllerSupport.h"
#import "Controller.h"
#import "Limelight.h"

typedef NS_ENUM(NSInteger, GPKind) { GPButton, GPStick, GPLeftTrigger, GPRightTrigger };

@interface GPControl : NSObject
@property GPKind kind;
@property int flag;            // button flag(s); stick click flag for sticks
@property BOOL isLeft;         // for sticks
@property CGPoint center;
@property CGFloat radius;
@property CGFloat hitRadius;
@property BOOL wide;           // pill-shaped (bumpers/triggers/menu keys)
@property (copy) NSString *label;
@property UIView *view;
@property UIView *thumb;
@property NSTimeInterval downTime;
@property CGFloat maxDrag;
@end
@implementation GPControl
@end

@implementation GamepadView {
    ControllerSupport *_support;
    Controller *_ctl;
    NSMutableArray<GPControl *> *_controls;
    NSMapTable<UITouch *, GPControl *> *_active;
}

- (instancetype)initWithControllerSupport:(ControllerSupport *)support controller:(Controller *)controller {
    self = [super initWithFrame:CGRectZero];
    _support = support;
    _ctl = controller;
    _active = [NSMapTable strongToStrongObjectsMapTable];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1.0];
    _controls = [NSMutableArray array];
    [self add:GPButton label:@"LB" flag:LB_FLAG wide:YES];
    [self add:GPButton label:@"RB" flag:RB_FLAG wide:YES];
    [self add:GPLeftTrigger label:@"LT" flag:0 wide:YES];
    [self add:GPRightTrigger label:@"RT" flag:0 wide:YES];
    [self add:GPStick label:@"" flag:LS_CLK_FLAG wide:NO].isLeft = YES;
    [self add:GPStick label:@"" flag:RS_CLK_FLAG wide:NO].isLeft = NO;
    [self add:GPButton label:@"▲" flag:UP_FLAG wide:NO];
    [self add:GPButton label:@"▼" flag:DOWN_FLAG wide:NO];
    [self add:GPButton label:@"◀" flag:LEFT_FLAG wide:NO];
    [self add:GPButton label:@"▶" flag:RIGHT_FLAG wide:NO];
    [self add:GPButton label:@"Y" flag:Y_FLAG wide:NO];
    [self add:GPButton label:@"A" flag:A_FLAG wide:NO];
    [self add:GPButton label:@"X" flag:X_FLAG wide:NO];
    [self add:GPButton label:@"B" flag:B_FLAG wide:NO];
    [self add:GPButton label:@"back" flag:BACK_FLAG wide:YES];
    [self add:GPButton label:@"start" flag:PLAY_FLAG wide:YES];
    [self add:GPButton label:@"guide" flag:SPECIAL_FLAG wide:YES];
    return self;
}

- (UIColor *)faceColor:(NSString *)l {
    if ([l isEqualToString:@"A"]) return [UIColor colorWithRed:0.35 green:0.8 blue:0.4 alpha:1];
    if ([l isEqualToString:@"B"]) return [UIColor colorWithRed:0.95 green:0.35 blue:0.35 alpha:1];
    if ([l isEqualToString:@"X"]) return [UIColor colorWithRed:0.35 green:0.6 blue:0.95 alpha:1];
    if ([l isEqualToString:@"Y"]) return [UIColor colorWithRed:0.97 green:0.8 blue:0.3 alpha:1];
    return nil;
}

- (GPControl *)add:(GPKind)kind label:(NSString *)label flag:(int)flag wide:(BOOL)wide {
    GPControl *c = [GPControl new];
    c.kind = kind; c.label = label; c.flag = flag; c.wide = wide;
    UIView *v = [UIView new];
    v.userInteractionEnabled = NO;
    v.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
    v.layer.borderWidth = 1.5;
    v.layer.borderColor = [UIColor colorWithWhite:0.38 alpha:1].CGColor;
    v.layer.shadowColor = [UIColor blackColor].CGColor;
    v.layer.shadowOpacity = 0.5; v.layer.shadowRadius = 3; v.layer.shadowOffset = CGSizeMake(0, 2);
    UILabel *l = [[UILabel alloc] init];
    l.text = label;
    l.textColor = [UIColor colorWithWhite:0.88 alpha:1];
    l.textAlignment = NSTextAlignmentCenter;
    l.tag = 1;
    l.adjustsFontSizeToFitWidth = YES;
    UIColor *face = [self faceColor:label];
    if (face) { l.textColor = face; v.layer.borderColor = [face colorWithAlphaComponent:0.7].CGColor; }
    [v addSubview:l];
    c.view = v;
    if (kind == GPStick) {
        v.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1];
        v.layer.borderWidth = 3;
        v.layer.borderColor = [UIColor colorWithWhite:0.32 alpha:1].CGColor;
        UIView *t = [UIView new];
        t.backgroundColor = [UIColor colorWithWhite:0.5 alpha:1];
        t.layer.borderWidth = 2;
        t.layer.borderColor = [UIColor colorWithWhite:0.7 alpha:1].CGColor;
        [v addSubview:t];
        c.thumb = t;
    }
    [self addSubview:v];
    [_controls addObject:c];
    return c;
}

- (void)setSideWidth:(CGFloat)sideWidth {
    _sideWidth = sideWidth;
    self.backgroundColor = sideWidth > 0 ? [UIColor clearColor] : [UIColor colorWithWhite:0.09 alpha:1.0];
    [self setNeedsLayout];
}

// Split layout: two 7 x 10 grids, left (LT LB, left stick, d-pad, back, guide) and right (RB RT,
// face buttons, right stick, start).
- (void)layoutSplit {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    // horizontal unit from the side width; vertical unit from the whole height, so the controls
    // spread over the pane instead of huddling in a band
    CGFloat s = _sideWidth / 7.0, sy = h / 10.0;
    CGFloat oyy = 0;
    CGFloat oxL = (_sideWidth - 7 * s) / 2, oxR = w - _sideWidth + (_sideWidth - 7 * s) / 2;
    NSDictionary<NSString *, NSArray<NSNumber *> *> *L = @{
        @"LT": @[@0.2, @0.4, @3.0, @1.0], @"LB": @[@3.8, @0.4, @3.0, @1.0],
        @"▲": @[@2.85, @5.6, @1.3, @1.3], @"◀": @[@1.55, @6.9, @1.3, @1.3], @"▶": @[@4.15, @6.9, @1.3, @1.3], @"▼": @[@2.85, @8.2, @1.3, @1.3],
        @"back": @[@0.1, @9.0, @1.9, @0.8], @"guide": @[@4.6, @9.0, @1.0, @1.0] };
    NSDictionary<NSString *, NSArray<NSNumber *> *> *R = @{
        @"RB": @[@0.2, @0.4, @3.0, @1.0], @"RT": @[@3.8, @0.4, @3.0, @1.0],
        @"Y": @[@2.75, @1.6, @1.5, @1.5], @"X": @[@1.2, @3.05, @1.5, @1.5], @"B": @[@4.3, @3.05, @1.5, @1.5], @"A": @[@2.75, @4.5, @1.5, @1.5],
        @"start": @[@5.0, @9.1, @1.9, @0.8] };
    for (GPControl *c in _controls) {
        CGPoint p; CGSize size;
        if (c.kind == GPStick) {
            CGFloat R_ = (c.isLeft ? 1.75 : 1.6) * s;
            CGPoint g = c.isLeft ? CGPointMake(3.5, 3.4) : CGPointMake(3.5, 8.0);
            p = CGPointMake((c.isLeft ? oxL : oxR) + g.x * s, oyy + g.y * sy);
            size = CGSizeMake(R_ * 2, R_ * 2);
            c.radius = R_; c.hitRadius = R_ * 1.2;
        } else {
            NSString *key = c.kind == GPLeftTrigger ? @"LT" : c.kind == GPRightTrigger ? @"RT" : c.label;
            NSArray<NSNumber *> *q = L[key]; CGFloat ox = oxL;
            if (q == nil) { q = R[key]; ox = oxR; }
            // the table holds top-left x, y and a size; the view is placed by its centre
            // round buttons grow 1.3x; the wide ones (triggers, back, start) keep their width, gain height
            CGFloat k = c.wide ? 1.0 : 1.3, kh = c.wide ? 1.6 : 1.3;
            size = CGSizeMake(q[2].doubleValue * s * k, q[3].doubleValue * s * kh);
            p = CGPointMake(ox + (q[0].doubleValue + q[2].doubleValue / 2) * s, oyy + (q[1].doubleValue + q[3].doubleValue / 2) * sy);
            c.radius = MIN(size.width, size.height) / 2;
            c.hitRadius = c.wide ? MAX(size.width, size.height) * 0.55 : c.radius * 1.25;
        }
        c.center = p;
        c.view.bounds = CGRectMake(0, 0, size.width, size.height);
        c.view.center = p;
        c.view.layer.cornerRadius = c.wide ? size.height / 2 : size.width / 2;
        UIView *lab = [c.view viewWithTag:1];
        lab.frame = c.view.bounds;
        ((UILabel *)lab).font = [UIFont systemFontOfSize:MAX(10, MIN(size.height * 0.42, 20)) weight:UIFontWeightBold];
        if (c.thumb) {
            CGFloat tr = c.radius * 0.5;
            c.thumb.bounds = CGRectMake(0, 0, tr * 2, tr * 2);
            c.thumb.layer.cornerRadius = tr;
            c.thumb.center = CGPointMake(size.width / 2, size.height / 2);
        }
    }
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (_sideWidth > 0 && [self controlAt:point] == nil) return nil;
    return [super hitTest:point withEvent:event];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_sideWidth > 0) { [self layoutSplit]; return; }
    // Design on an 18 x 10 grid, scaled to fit and centred, so nothing can overlap
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat s = MIN(w / 18.0, h / 10.0);
    CGFloat ox = (w - 18 * s) / 2, oy = (h - 10 * s) / 2;
    NSDictionary<NSString *, NSArray<NSNumber *> *> *pos = @{   // x, y, w, h (grid units)
        @"LT": @[@1.4, @0.8, @2.2, @1.0], @"LB": @[@4.0, @0.8, @2.2, @1.0],
        @"RB": @[@14.0, @0.8, @2.2, @1.0], @"RT": @[@16.6, @0.8, @2.2, @1.0],
        @"back": @[@7.2, @3.4, @1.7, @0.8], @"guide": @[@9.0, @3.4, @1.0, @1.0], @"start": @[@10.8, @3.4, @1.7, @0.8],
        @"▲": @[@6.2, @6.5, @1.3, @1.3], @"▼": @[@6.2, @8.7, @1.3, @1.3], @"◀": @[@5.1, @7.6, @1.3, @1.3], @"▶": @[@7.3, @7.6, @1.3, @1.3],
        @"Y": @[@15.0, @2.6, @1.5, @1.5], @"A": @[@15.0, @5.4, @1.5, @1.5], @"X": @[@13.6, @4.0, @1.5, @1.5], @"B": @[@16.4, @4.0, @1.5, @1.5],
    };
    for (GPControl *c in _controls) {
        CGPoint p; CGSize size;
        if (c.kind == GPStick) {
            CGFloat R = 1.7 * s;
            p = c.isLeft ? CGPointMake(3.4, 4.8) : CGPointMake(11.8, 7.5);
            p = CGPointMake(ox + p.x * s, oy + p.y * s);
            size = CGSizeMake(R * 2, R * 2);
            c.radius = R; c.hitRadius = R * 1.2;
        } else {
            NSString *key = c.kind == GPLeftTrigger ? @"LT" : c.kind == GPRightTrigger ? @"RT" : c.label;
            NSArray<NSNumber *> *q = pos[key];
            p = CGPointMake(ox + q[0].doubleValue * s, oy + q[1].doubleValue * s);
            size = CGSizeMake(q[2].doubleValue * s, q[3].doubleValue * s);
            c.radius = MIN(size.width, size.height) / 2;
            c.hitRadius = c.wide ? MAX(size.width, size.height) * 0.55 : c.radius * 1.25;
        }
        c.center = p;
        c.view.bounds = CGRectMake(0, 0, size.width, size.height);
        c.view.center = p;
        c.view.layer.cornerRadius = c.wide ? size.height / 2 : size.width / 2;
        if (c.wide && size.width == size.height) c.view.layer.cornerRadius = size.width / 2;
        UIView *lab = [c.view viewWithTag:1];
        lab.frame = c.view.bounds;
        ((UILabel *)lab).font = [UIFont systemFontOfSize:MAX(11, MIN(size.height * 0.42, 22)) weight:UIFontWeightBold];
        if (c.thumb) {
            CGFloat tr = c.radius * 0.5;
            c.thumb.bounds = CGRectMake(0, 0, tr * 2, tr * 2);
            c.thumb.layer.cornerRadius = tr;
            c.thumb.center = CGPointMake(size.width / 2, size.height / 2);
        }
    }
}

- (GPControl *)controlAt:(CGPoint)pt {
    GPControl *best = nil; CGFloat bestD = CGFLOAT_MAX;
    for (GPControl *c in _controls) {
        CGFloat d = hypot(pt.x - c.center.x, pt.y - c.center.y);
        if (d <= c.hitRadius && d < bestD) { best = c; bestD = d; }
    }
    return best;
}

- (void)setPressed:(BOOL)on control:(GPControl *)c {
    if (c.kind == GPStick) return;
    c.view.backgroundColor = on ? [UIColor colorWithWhite:0.5 alpha:1] : [UIColor colorWithWhite:0.22 alpha:1];
    c.view.transform = on ? CGAffineTransformMakeScale(0.94, 0.94) : CGAffineTransformIdentity;
}

- (void)press:(GPControl *)c down:(BOOL)down {
    if (c.kind == GPLeftTrigger) [_support updateLeftTrigger:_ctl left:down ? 0xFF : 0];
    else if (c.kind == GPRightTrigger) [_support updateRightTrigger:_ctl right:down ? 0xFF : 0];
    else if (down) [_support setButtonFlag:_ctl flags:c.flag];
    else [_support clearButtonFlag:_ctl flags:c.flag];
    [_support updateFinished:_ctl];
    [self setPressed:down control:c];
}

- (void)moveStick:(GPControl *)c to:(CGPoint)pt {
    CGFloat ox = pt.x - c.center.x, oy = pt.y - c.center.y;
    CGFloat len = hypot(ox, oy);
    if (len > c.radius) { ox *= c.radius / len; oy *= c.radius / len; len = c.radius; }
    c.maxDrag = MAX(c.maxDrag, len);
    c.thumb.center = CGPointMake(c.view.bounds.size.width / 2 + ox, c.view.bounds.size.height / 2 + oy);
    short x = (short)(0x7FFE * ox / c.radius), y = (short)(0x7FFE * -oy / c.radius);
    if (c.isLeft) [_support updateLeftStick:_ctl x:x y:y];
    else [_support updateRightStick:_ctl x:x y:y];
    [_support updateFinished:_ctl];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        GPControl *c = [self controlAt:[t locationInView:self]];
        if (c == nil) continue;
        [_active setObject:c forKey:t];
        c.downTime = event.timestamp;
        c.maxDrag = 0;
        if (c.kind == GPStick) [self moveStick:c to:[t locationInView:self]];
        else [self press:c down:YES];
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        GPControl *c = [_active objectForKey:t];
        if (c.kind == GPStick) [self moveStick:c to:[t locationInView:self]];
    }
}

- (void)finish:(NSSet<UITouch *> *)touches event:(UIEvent *)event cancelled:(BOOL)cancelled {
    for (UITouch *t in touches) {
        GPControl *c = [_active objectForKey:t];
        if (c == nil) continue;
        [_active removeObjectForKey:t];
        if (c.kind == GPStick) {
            c.thumb.center = CGPointMake(c.view.bounds.size.width / 2, c.view.bounds.size.height / 2);
            if (c.isLeft) [_support updateLeftStick:_ctl x:0 y:0]; else [_support updateRightStick:_ctl x:0 y:0];
            [_support updateFinished:_ctl];
            // A quick tap without dragging clicks the stick (L3/R3)
            if (!cancelled && c.maxDrag < 8 && event.timestamp - c.downTime < 0.25) {
                [_support setButtonFlag:_ctl flags:c.flag];
                [_support updateFinished:_ctl];
                GPControl *cc = c;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    [self->_support clearButtonFlag:self->_ctl flags:cc.flag];
                    [self->_support updateFinished:self->_ctl];
                });
            }
        } else {
            [self press:c down:NO];
        }
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finish:touches event:event cancelled:NO]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finish:touches event:event cancelled:YES]; }

- (void)releaseAll {
    for (GPControl *c in _controls) {
        if (c.kind == GPStick) {
            if (c.isLeft) [_support updateLeftStick:_ctl x:0 y:0]; else [_support updateRightStick:_ctl x:0 y:0];
        } else if (c.kind == GPLeftTrigger) [_support updateLeftTrigger:_ctl left:0];
        else if (c.kind == GPRightTrigger) [_support updateRightTrigger:_ctl right:0];
        else [_support clearButtonFlag:_ctl flags:c.flag];
    }
    [_support updateFinished:_ctl];
    [_active removeAllObjects];
}

@end
