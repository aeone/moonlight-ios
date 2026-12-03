//  DeckView.h
//  Stream-Deck-style grid of macro buttons for the bottom half of the laptop view.
//  Proof of concept: pages of buttons that tap a key (or key combo) on the host.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface DeckView : UIView
- (void)releaseAll;
@end

NS_ASSUME_NONNULL_END
