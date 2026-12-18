//  SVGIcon.m

#import "SVGIcon.h"

// SVG path data, 24x24 view box, stroked (no fill)
static NSDictionary<NSString *, NSString *> *Paths(void) {
    return @{
        @"keyboard": @"M4 6 H20 C21.1 6 22 6.9 22 8 V16 C22 17.1 21.1 18 20 18 H4 C2.9 18 2 17.1 2 16 V8 C2 6.9 2.9 6 4 6 Z"
                     @" M6 10 H6.5 M9.5 10 H10 M13 10 H13.5 M16.5 10 H17 M6 13 H6.5 M9.5 13 H10 M13 13 H13.5 M16.5 13 H17 M8 15.5 H16",
        @"gamepad": @"M7 8 H17 C20 8 22 11 22 14 C22 16 21 17 19.5 17 C18 17 17.5 16 16.5 15 H7.5 C6.5 16 6 17 4.5 17 C3 17 2 16 2 14 C2 11 4 8 7 8 Z"
                    @" M7 10.5 V13.5 M5.5 12 H8.5 M16 11.2 H16.4 M18 12.8 H18.4",
        @"wowpad":  @"M2 8 H6 C7 8 7.5 8.8 7.5 9.5 V14.5 C7.5 15.2 7 16 6 16 H2 Z M22 8 H18 C17 8 16.5 8.8 16.5 9.5 V14.5 C16.5 15.2 17 16 18 16 H22 Z M10 7 H14 V17 H10 Z",
        @"cog":     @"M12 9 C13.7 9 15 10.3 15 12 C15 13.7 13.7 15 12 15 C10.3 15 9 13.7 9 12 C9 10.3 10.3 9 12 9 Z M12 3 V6 M12 18 V21 M3 12 H6 M18 12 H21 M5.6 5.6 L7.8 7.8 M16.2 16.2 L18.4 18.4 M5.6 18.4 L7.8 16.2 M16.2 7.8 L18.4 5.6",
        @"system":  @"M3 4.5 H21 V16 H3 Z M3 8.5 H21 M5.5 6.5 H6 M8 6.5 H8.5 M8 20 H16 M12 16 V20",
        @"buttons": @"M4 4 H10 V10 H4 Z M14 4 H20 V10 H14 Z M4 14 H10 V20 H4 Z M14 14 H20 V20 H14 Z",
        @"gauge":   @"M3 18 C3 10.5 7 5.5 12 5.5 C17 5.5 21 10.5 21 18 M12 18 L16.5 10.5 M5.5 18 H7 M17 18 H18.5 M12 8 V9",
        @"shield":  @"M12 3 L20 6 V12 C20 17 16.5 20 12 21.5 C7.5 20 4 17 4 12 V6 Z M12 8 V16 M8.5 11 H15.5",
        @"zoom":    @"M17 10.5 C17 14.1 14.1 17 10.5 17 C6.9 17 4 14.1 4 10.5 C4 6.9 6.9 4 10.5 4 C14.1 4 17 6.9 17 10.5 Z M15.5 15.5 L20.5 20.5 M8 10.5 H13 M10.5 8 V13",
    };
}

// Parses M L H V C Z (upper and lower case) into a path
static CGPathRef PathFromSVG(NSString *d) {
    CGMutablePathRef path = CGPathCreateMutable();
    NSScanner *sc = [NSScanner scannerWithString:d];
    sc.charactersToBeSkipped = [NSCharacterSet characterSetWithCharactersInString:@" ,\n\t"];
    NSCharacterSet *cmds = [NSCharacterSet characterSetWithCharactersInString:@"MmLlHhVvCcZz"];
    CGPoint cur = CGPointZero, start = CGPointZero;
    NSString *cmd = nil;
    while (!sc.atEnd) {
        NSString *c = nil;
        if ([sc scanCharactersFromSet:cmds intoString:&c]) { cmd = [c substringFromIndex:c.length - 1]; }
        if (cmd == nil) break;
        BOOL rel = [cmd isEqualToString:cmd.lowercaseString];
        unichar k = [cmd.uppercaseString characterAtIndex:0];
        double v[6];
        int need = k == 'M' || k == 'L' ? 2 : k == 'H' || k == 'V' ? 1 : k == 'C' ? 6 : 0;
        if (need == 0) { CGPathCloseSubpath(path); cur = start; cmd = nil; continue; }
        BOOL ok = YES;
        for (int i = 0; i < need; i++) if (![sc scanDouble:&v[i]]) { ok = NO; break; }
        if (!ok) break;
        CGFloat ox = rel ? cur.x : 0, oy = rel ? cur.y : 0;
        switch (k) {
            case 'M': cur = CGPointMake(ox + v[0], oy + v[1]); start = cur; CGPathMoveToPoint(path, NULL, cur.x, cur.y); cmd = rel ? @"l" : @"L"; break;
            case 'L': cur = CGPointMake(ox + v[0], oy + v[1]); CGPathAddLineToPoint(path, NULL, cur.x, cur.y); break;
            case 'H': cur.x = ox + v[0]; CGPathAddLineToPoint(path, NULL, cur.x, cur.y); break;
            case 'V': cur.y = oy + v[0]; CGPathAddLineToPoint(path, NULL, cur.x, cur.y); break;
            case 'C':
                CGPathAddCurveToPoint(path, NULL, ox + v[0], oy + v[1], ox + v[2], oy + v[3], ox + v[4], oy + v[5]);
                cur = CGPointMake(ox + v[4], oy + v[5]); break;
        }
    }
    return path;
}

@implementation SVGIcon

+ (UIImage *)imageNamed:(NSString *)name pointSize:(CGFloat)size {
    NSString *d = Paths()[name];
    if (d == nil) return nil;
    CGPathRef p = PathFromSVG(d);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGFloat s = size / 24.0;
        CGContextScaleCTM(c, s, s);
        CGContextSetStrokeColorWithColor(c, UIColor.blackColor.CGColor);
        CGContextSetLineWidth(c, 1.8);
        CGContextSetLineCap(c, kCGLineCapRound);
        CGContextSetLineJoin(c, kCGLineJoinRound);
        CGContextAddPath(c, p);
        CGContextStrokePath(c);
    }];
    CGPathRelease(p);
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@end
