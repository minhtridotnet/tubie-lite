#import <UIKit/UIKit.h>

@interface TLRefreshHeader : UIView {
    UILabel *label;
    UIView *arrow;
    UIActivityIndicatorView *spinner;
    BOOL armed, refreshing;
    CGFloat originalTop;
}
@property(nonatomic,readonly) BOOL refreshing;
- (void)track:(UIScrollView *)scroll;
- (BOOL)begin:(UIScrollView *)scroll;
- (void)finish:(UIScrollView *)scroll;
@end
