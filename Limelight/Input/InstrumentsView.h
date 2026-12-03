//  InstrumentsView.h
//  Shows a web page (e.g. the SC Telemetry Deck web app on the host PC) in the bottom half.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface InstrumentsView : UIView
- (instancetype)initWithHost:(nullable NSString *)host;
@end

NS_ASSUME_NONNULL_END
