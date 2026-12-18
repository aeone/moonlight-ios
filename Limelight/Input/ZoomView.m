//  ZoomView.m

#import "ZoomView.h"
#import "StreamView.h"
#import "VideoDecoderRenderer.h"
#import "Limelight.h"
@import AVFoundation;

static BOOL gHeld;

@implementation ZoomView {
    __weak StreamView *_stream;
    UIView *_mapBox;
    AVSampleBufferDisplayLayer *_mirror;
    CAShapeLayer *_viewport;
    UILabel *_label;
    UIButton *_plus, *_minus, *_native, *_fit, *_hold;
    CGFloat _zoom, _nativeZoom;
    CGPoint _center;
}

- (instancetype)initWithStreamView:(StreamView *)streamView {
    self = [super initWithFrame:CGRectZero];
    _stream = streamView;
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];

    _mapBox = [[UIView alloc] init];
    _mapBox.backgroundColor = UIColor.blackColor;
    _mapBox.layer.borderColor = [UIColor colorWithWhite:0.4 alpha:1].CGColor;
    _mapBox.layer.borderWidth = 1;
    _mapBox.clipsToBounds = YES;
    [self addSubview:_mapBox];

    _mirror = [[AVSampleBufferDisplayLayer alloc] init];
    _mirror.videoGravity = AVLayerVideoGravityResize;
    [_mapBox.layer addSublayer:_mirror];
    [VideoDecoderRenderer setMirrorLayer:_mirror];
    LiRequestIdrFrame();     // a full frame, so the minimap starts clean

    _viewport = [CAShapeLayer layer];
    _viewport.strokeColor = UIColor.systemYellowColor.CGColor;
    _viewport.fillColor = [UIColor colorWithRed:1 green:0.85 blue:0 alpha:0.12].CGColor;
    _viewport.lineWidth = 2;
    [_mapBox.layer addSublayer:_viewport];

    _label = [[UILabel alloc] init];
    _label.textColor = UIColor.whiteColor;
    _label.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightSemibold];
    _label.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_label];

    _plus = [self button:@"+" action:@selector(zoomIn)];
    _minus = [self button:@"−" action:@selector(zoomOut)];
    _native = [self button:@"100%" action:@selector(goNative)];
    _fit = [self button:@"Fit" action:@selector(goFit)];
    _hold = [self button:@"Hold" action:@selector(toggleHold)];

    _center = CGPointMake(0.5, 0.5);
    _zoom = 1;
    if (gHeld) {
        // pick up where the held zoom is
        _zoom = MAX(1, [streamView currentZoom]);
        _center = [streamView currentZoomCenter];
        _nativeZoom = [streamView zoomForNativePixels];
        dispatch_async(dispatch_get_main_queue(), ^{ [self apply]; });
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ [self goNative]; });
    }
    [self styleHold];
    return self;
}

- (void)styleHold {
    [_hold setTitle:gHeld ? @"Held" : @"Hold" forState:UIControlStateNormal];
    _hold.backgroundColor = gHeld ? [UIColor colorWithRed:0.75 green:0.58 blue:0.05 alpha:1] : [UIColor colorWithWhite:0.25 alpha:1];
}

- (void)toggleHold {
    gHeld = !gHeld;
    [self styleHold];
}

+ (BOOL)held { return gHeld; }

+ (void)releaseHoldOnStream:(StreamView *)streamView {
    if (!gHeld) return;
    gHeld = NO;
    [streamView setZoom:1 center:CGPointMake(0.5, 0.5)];
}

- (UIButton *)button:(NSString *)title action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    b.tintColor = UIColor.whiteColor;
    b.backgroundColor = [UIColor colorWithWhite:0.25 alpha:1];
    b.layer.cornerRadius = 8;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}

- (void)apply {
    StreamView *s = _stream;
    if (s == nil) return;
    [s setZoom:_zoom center:_center];
    CGRect vp = [s zoomViewport];
    _center = CGPointMake(CGRectGetMidX(vp), CGRectGetMidY(vp));
    if (_zoom <= 1.001) vp = CGRectMake(0, 0, 1, 1);
    CGRect m = _mapBox.bounds;
    CGRect r = CGRectMake(vp.origin.x * m.size.width, vp.origin.y * m.size.height, vp.size.width * m.size.width, vp.size.height * m.size.height);
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _viewport.path = [UIBezierPath bezierPathWithRect:r].CGPath;
    [CATransaction commit];
    _label.text = [NSString stringWithFormat:@"%d%%", (int)lround(_zoom / MAX(_nativeZoom, 0.01) * 100)];
}

- (void)zoomIn { _zoom = MIN(_zoom * 1.4, MAX(_nativeZoom, 1) * 6); [self apply]; }
- (void)zoomOut { _zoom = MAX(_zoom / 1.4, 1); [self apply]; }
- (void)goNative { _nativeZoom = [_stream zoomForNativePixels]; _zoom = _nativeZoom; [self apply]; }
- (void)goFit { _zoom = 1; [self apply]; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, pad = 10, col = 92;
    CGFloat aspect = 16.0 / 9.0;
    CGSize sz = [_stream bounds].size;
    (void)sz;
    CGFloat maxW = w - 3 * pad - col, maxH = h - 2 * pad;
    CGFloat mw = maxW, mh = mw / aspect;
    if (mh > maxH) { mh = maxH; mw = mh * aspect; }
    _mapBox.frame = CGRectMake(pad, pad, mw, mh);
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _mirror.frame = _mapBox.bounds;
    [CATransaction commit];
    CGFloat x = w - pad - col, y = pad, bh = 44;
    _label.frame = CGRectMake(x, y, col, 28); y += 34;
    _plus.frame = CGRectMake(x, y, col, bh); y += bh + 8;
    _minus.frame = CGRectMake(x, y, col, bh); y += bh + 8;
    _native.frame = CGRectMake(x, y, col, bh); y += bh + 8;
    _fit.frame = CGRectMake(x, y, col, bh); y += bh + 8;
    _hold.frame = CGRectMake(x, y, col, bh);
    [self apply];
}

- (void)pan:(NSSet<UITouch *> *)touches {
    CGPoint p = [touches.anyObject locationInView:_mapBox];
    CGSize m = _mapBox.bounds.size;
    if (m.width <= 0) return;
    _center = CGPointMake(MIN(MAX(p.x / m.width, 0), 1), MIN(MAX(p.y / m.height, 0), 1));
    [self apply];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (CGRectContainsPoint(_mapBox.frame, [touches.anyObject locationInView:self])) [self pan:touches];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (CGRectContainsPoint(CGRectInset(_mapBox.frame, -40, -40), [touches.anyObject locationInView:self])) [self pan:touches];
}

- (void)stop {
    [VideoDecoderRenderer setMirrorLayer:nil];
    if (!gHeld) [_stream setZoom:1 center:CGPointMake(0.5, 0.5)];
}

@end
