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
    self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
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

- (GPControl *)add:(GPKind)kind label:(NSString *)label flag:(int)flag wide:(BOOL)wide {
    GPControl *c = [GPControl new];
    c.kind = kind; c.label = label; c.flag = flag; c.wide = wide;
    UIView *v = [UIView new];
    v.userInteractionEnabled = NO;
    v.backgroundColor = [UIColor colorWithWhite:0.24 alpha:1];
    UILabel *l = [[UILabel alloc] init];
    l.text = label;
    l.textColor = [UIColor colorWithWhite:0.85 alpha:1];
    l.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    l.textAlignment = NSTextAlignmentCenter;
    l.tag = 1;
    l.adjustsFontSizeToFitWidth = YES;
    [v addSubview:l];
    c.view = v;
    if (kind == GPStick) {
        v.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1];
        v.layer.borderWidth = 2;
        v.layer.borderColor = [UIColor colorWithWhite:0.35 alpha:1].CGColor;
        UIView *t = [UIView new];
        t.backgroundColor = [UIColor colorWithWhite:0.45 alpha:1];
        [v addSubview:t];
        c.thumb = t;
    }
    [self addSubview:v];
    [_controls addObject:c];
    return c;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat u = MIN(h / 6.5, w / 13);
    CGFloat dx = w * 0.5, dy = h * 0.5;
    (void)dx; (void)dy;
    CGPoint lsC = CGPointMake(w * 0.17, h * 0.42), dpC = CGPointMake(w * 0.36, h * 0.76);
    CGPoint rsC = CGPointMake(w * 0.64, h * 0.76), abC = CGPointMake(w * 0.83, h * 0.42);
    for (GPControl *c in _controls) {
        NSString *L = c.label;
        CGPoint p = CGPointZero; CGFloat r = u * 0.7;
        if (c.kind == GPStick) { r = u * 1.7; p = c.isLeft ? lsC : rsC; }
        else if (c.kind == GPLeftTrigger) { p = CGPointMake(u * 1.6, u * 0.6); }
        else if (c.kind == GPRightTrigger) { p = CGPointMake(w - u * 1.6, u * 0.6); }
        else if ([L isEqualToString:@"LB"]) { p = CGPointMake(u * 4.4, u * 0.6); }
        else if ([L isEqualToString:@"RB"]) { p = CGPointMake(w - u * 4.4, u * 0.6); }
        else if ([L isEqualToString:@"▲"]) p = CGPointMake(dpC.x, dpC.y - u * 1.15);
        else if ([L isEqualToString:@"▼"]) p = CGPointMake(dpC.x, dpC.y + u * 1.15);
        else if ([L isEqualToString:@"◀"]) p = CGPointMake(dpC.x - u * 1.15, dpC.y);
        else if ([L isEqualToString:@"▶"]) p = CGPointMake(dpC.x + u * 1.15, dpC.y);
        else if ([L isEqualToString:@"Y"]) p = CGPointMake(abC.x, abC.y - u * 1.3);
        else if ([L isEqualToString:@"A"]) p = CGPointMake(abC.x, abC.y + u * 1.3);
        else if ([L isEqualToString:@"X"]) p = CGPointMake(abC.x - u * 1.3, abC.y);
        else if ([L isEqualToString:@"B"]) p = CGPointMake(abC.x + u * 1.3, abC.y);
        else if ([L isEqualToString:@"back"]) p = CGPointMake(w * 0.5 - u * 2.2, h * 0.36);
        else if ([L isEqualToString:@"start"]) p = CGPointMake(w * 0.5 + u * 2.2, h * 0.36);
        else if ([L isEqualToString:@"guide"]) p = CGPointMake(w * 0.5, h * 0.36);
        c.center = p; c.radius = r;
        c.hitRadius = c.wide ? u * 1.3 : r * (c.kind == GPStick ? 1.15 : 1.35);
        CGSize size = c.wide ? CGSizeMake(u * 2.3, u * 1.0) : CGSizeMake(r * 2, r * 2);
        if ([L isEqualToString:@"back"] || [L isEqualToString:@"start"] || [L isEqualToString:@"guide"]) size = CGSizeMake(u * 1.8, u * 0.8);
        c.view.bounds = CGRectMake(0, 0, size.width, size.height);
        c.view.center = p;
        c.view.layer.cornerRadius = c.wide ? size.height / 2 : size.width / 2;
        UIView *lab = [c.view viewWithTag:1];
        lab.frame = c.view.bounds;
        if (c.thumb) {
            CGFloat tr = r * 0.5;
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
    c.view.backgroundColor = on ? [UIColor colorWithWhite:0.55 alpha:1] : [UIColor colorWithWhite:0.24 alpha:1];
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
