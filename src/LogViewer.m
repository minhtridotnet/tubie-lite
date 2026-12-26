#import "LogViewer.h"
#import "Diagnostics.h"

@protocol TLPanelDelegate
- (void)showPanel:(UIViewController *)panel;
- (void)hidePanel:(UIViewController *)panel;
@end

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
    UISegmentedControl *level = [[[UISegmentedControl alloc] initWithItems:
        [NSArray arrayWithObjects:@"Important", @"Full", @"Off", nil]] autorelease];
    level.frame = CGRectMake(8, 6, width-16, 32);
    level.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    NSInteger stored = [[NSUserDefaults standardUserDefaults] integerForKey:@"LogLevel"];
    level.selectedSegmentIndex = stored >= 0 && stored <= TLLogOff ? stored : TLLogImportant;
    [level addTarget:self action:@selector(changeLevel:) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:level];
    files = [[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:@"Current Log", @"Previous Log", nil]] autorelease];
    files.frame = CGRectMake(8, 44, width-16, 32);
    files.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    files.selectedSegmentIndex = 0;
    [files addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:files];

    UIButton *refresh = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    refresh.frame = CGRectMake(8, 82, width/3-12, 34);
    refresh.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleRightMargin;
    [refresh setTitle:@"Refresh" forState:UIControlStateNormal];
    [refresh addTarget:self action:@selector(refresh) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:refresh];
    older = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    older.frame = CGRectMake(width/3+4, 82, width/3-8, 34);
    older.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [older setTitle:@"Older" forState:UIControlStateNormal];
    [older addTarget:self action:@selector(readPage) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:older];
    UIButton *clear = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    clear.frame = CGRectMake(2*width/3+4, 82, width/3-12, 34);
    clear.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin;
    [clear setTitle:@"Clear Logs" forState:UIControlStateNormal];
    [clear addTarget:self action:@selector(confirmClear) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:clear];
    logText = [[[UITextView alloc] initWithFrame:CGRectMake(0, 122, width, self.view.bounds.size.height-122)] autorelease];
    logText.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    logText.editable = NO;
    logText.font = [UIFont fontWithName:@"Courier" size:12];
    [self.view addSubview:logText];
    [self refresh];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [(id<TLPanelDelegate>)[[UIApplication sharedApplication] delegate] showPanel:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [(id<TLPanelDelegate>)[[UIApplication sharedApplication] delegate] hidePanel:self];
}

- (void)reservePlaybackHeight:(CGFloat)height {
    CGRect frame = logText.frame;
    frame.size.height += playbackHeight - height;
    playbackHeight = height;
    logText.frame = frame;
}

- (void)changeLevel:(UISegmentedControl *)sender {
    [[NSUserDefaults standardUserDefaults] setInteger:sender.selectedSegmentIndex forKey:@"LogLevel"];
    [self refresh];
}

- (void)confirmClear {
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Clear Logs?"
        message:@"Delete the current and previous diagnostic logs?" delegate:self
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Clear", nil] autorelease];
    [alert show];
}

- (void)alertView:(UIAlertView *)alert clickedButtonAtIndex:(NSInteger)index {
    if (index == alert.cancelButtonIndex) return;
    BOOL cleared = TLClearLogs(TLLogPath());
    [self refresh];
    if (!cleared) {
        UIAlertView *error = [[[UIAlertView alloc] initWithTitle:@"Cannot Clear Logs" message:nil
            delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
        [error show];
    }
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
