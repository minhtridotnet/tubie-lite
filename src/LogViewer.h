#import <UIKit/UIKit.h>

@interface TLLogViewer : UIViewController {
    UITextView *logText;
    UISegmentedControl *files;
    UIButton *older;
    long long before;
}
@end
