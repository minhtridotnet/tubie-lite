#import <UIKit/UIKit.h>
#import "YouTube.h"

@interface TLAdvanced : UITableViewController <UITextFieldDelegate, TLJobDelegate> {
    NSInteger panel;
    NSMutableArray *clients;
    UITextField *address, *testID;
    TLJob *test;
}
@end
