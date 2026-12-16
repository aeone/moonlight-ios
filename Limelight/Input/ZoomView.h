//  ZoomView.h
//  Bottom-half zoom mode: the stream above is magnified; this shows a minimap of the whole picture with the
//  visible part outlined. Drag on the minimap to move around; buttons change the zoom.

#import <UIKit/UIKit.h>

@class StreamView;

NS_ASSUME_NONNULL_BEGIN

@interface ZoomView : UIView
- (instancetype)initWithStreamView:(StreamView *)streamView;
- (void)stop;     // puts the stream back to fitted
@end

NS_ASSUME_NONNULL_END
