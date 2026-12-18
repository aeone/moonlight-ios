//  InstrumentsView.h
//  Shows a web page (e.g. the SC Telemetry Deck web app on the host PC) in the bottom half.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface InstrumentsView : UIView
- (instancetype)initWithHost:(nullable NSString *)host;
// port: the page's port on the stream host; key: where the changed address is remembered
- (instancetype)initWithHost:(nullable NSString *)host port:(NSInteger)port key:(NSString *)key;
// If the first address cannot be reached, try this one once
@property (nonatomic, copy, nullable) NSString *fallbackURL;
@end

// The one settings pane for the whole bottom half: page addresses and resets
@interface InstrumentsSettingsView : UIView {
    NSString *_host;
}
- (instancetype)initWithHost:(nullable NSString *)host;
@end

NS_ASSUME_NONNULL_END
