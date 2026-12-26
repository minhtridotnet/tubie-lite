#import <UIKit/UIKit.h>

@interface TLLogViewer : UIViewController <UIAlertViewDelegate> {
    UITextView *logText;
    UISegmentedControl *files;
    UIButton *older;
    long long before;
    CGFloat playbackHeight;
}
- (void)reservePlaybackHeight:(CGFloat)height;
@end
