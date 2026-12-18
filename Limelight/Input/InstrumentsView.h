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
- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port key:(NSString *)key path:(NSString *)path;
@end

// The one settings pane for the whole bottom half: page addresses and resets
@interface InstrumentsSettingsView : UIView {
    NSString *_host;
}
- (instancetype)initWithHost:(nullable NSString *)host;
// Called when the Other > Star Citizen telemetry deck button is tapped
@property (nonatomic, copy, nullable) void (^onOpenTelemetry)(void);
@end

NS_ASSUME_NONNULL_END
