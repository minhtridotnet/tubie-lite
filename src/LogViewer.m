#import "LogViewer.h"
#import "Diagnostics.h"

@interface TLLogViewer ()
- (void)refresh;
- (void)readPage;
@end

@implementation TLLogViewer
- (NSString *)path {
    return files.selectedSegmentIndex == 1 ? [TLLogPath() stringByAppendingString:@".1"] : TLLogPath();
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Diagnostic Log";
    self.view.backgroundColor = [UIColor whiteColor];
    self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Path"
        style:UIBarButtonItemStyleBordered target:self action:@selector(showPath)] autorelease];
    CGFloat width = self.view.bounds.size.width;
    files = [[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:@"Current Log", @"Previous Log", nil]] autorelease];
    files.frame = CGRectMake(8, 6, width-16, 32);
    files.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    files.selectedSegmentIndex = 0;
    [files addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:files];

    UIButton *refresh = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    refresh.frame = CGRectMake(8, 44, width/2-12, 34);
    refresh.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleRightMargin;
    [refresh setTitle:@"Refresh" forState:UIControlStateNormal];
    [refresh addTarget:self action:@selector(refresh) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:refresh];
    older = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    older.frame = CGRectMake(width/2+4, 44, width/2-12, 34);
    older.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin;
    [older setTitle:@"Older Entries" forState:UIControlStateNormal];
    [older addTarget:self action:@selector(readPage) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:older];
    logText = [[[UITextView alloc] initWithFrame:CGRectMake(0, 84, width, self.view.bounds.size.height-84)] autorelease];
    logText.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    logText.editable = NO;
    logText.font = [UIFont fontWithName:@"Courier" size:12];
    [self.view addSubview:logText];
    [self refresh];
}

- (void)refresh {
    before = -1;
    [self readPage];
}

- (void)readPage {
    NSString *text = TLReadLogPage([self path], &before);
    logText.text = [text length] ? text : @"No log entries available.";
    [logText setContentOffset:CGPointZero animated:NO];
    older.enabled = text && before > 0;
}

- (void)showPath {
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Diagnostic Log" message:[self path]
                        delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [alert show];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || orientation != UIInterfaceOrientationPortraitUpsideDown;
}
@end
