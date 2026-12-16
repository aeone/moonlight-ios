//  InstrumentsView.h
//  Shows a web page (e.g. the SC Telemetry Deck web app on the host PC) in the bottom half.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface InstrumentsView : UIView
- (instancetype)initWithHost:(nullable NSString *)host;
// port: the page's port on the stream host; key: where the changed address is remembered
- (instancetype)initWithHost:(nullable NSString *)host port:(NSInteger)port key:(NSString *)key;
@end

NS_ASSUME_NONNULL_END
