//  SVGIcon.h
//  Small line icons written as SVG path data (24x24 view box), drawn as template images.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SVGIcon : NSObject
// name: keyboard, gamepad, buttons, gauge, shield, zoom
+ (UIImage *)imageNamed:(NSString *)name pointSize:(CGFloat)size;
@end

NS_ASSUME_NONNULL_END
