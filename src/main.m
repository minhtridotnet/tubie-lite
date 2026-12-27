#import "Player.h"
#import "YouTube.h"
#import "Diagnostics.h"
#import "HTTP.h"
#import "Transport.h"
#import "LogViewer.h"
#import "Advanced.h"
#include <sys/sysctl.h>
#include <math.h>

#ifndef TL_BUILD_ID
#define TL_BUILD_ID "local"
#endif

static NSString * const RecentSearches = @"recentSearches";
static NSString * const History = @"History";
static NSString * const Later = @"Watch Later";
static NSString * const Channels = @"Subscriptions";

static NSUserDefaults *defaults(void) {
    return [NSUserDefaults standardUserDefaults];
}

static NSArray *library(NSString *key) {
    return [defaults() arrayForKey:key] ?: [NSArray array];
}

static void save(NSString *key, NSDictionary *item, BOOL toggle) {
    NSMutableArray *items = [NSMutableArray arrayWithArray:library(key)];
    NSString *identity = [key isEqualToString:Channels] ? @"channel" : @"id";
    BOOL found = NO;
    for (NSDictionary *old in library(key)) {
        if ([[old objectForKey:identity] isEqual:[item objectForKey:identity]]) {
            [items removeObject:old];
            found = YES;
        }
    }
    if (!toggle || !found) [items insertObject:item atIndex:0];
    if ([items count] > 100) [items removeLastObject];
    [defaults() setObject:items forKey:key];
}

static void alert(NSString *message) {
    UIAlertView *view = [[[UIAlertView alloc] initWithTitle:@"Tubie Lite" message:message delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [view show];
}

static void playbackAlert(NSString *message) {
    UIAlertView *view = [[[UIAlertView alloc] initWithTitle:@"Cannot Play Video" message:message
                        delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [view show];
}

static UIImage *placeholder(void) {
    static UIImage *image;
    if (!image) {
        NSString *path = [[NSBundle mainBundle] pathForResource:@"Placeholder" ofType:@"png"];
        if (path) image = [[UIImage alloc] initWithContentsOfFile:path];
    }
    return image;
}

typedef enum { Menu, Library, Browse, Shorts, Search, Local, Settings, Detail, Comments, About, Interval } Page;

static NSString *pageName(Page page) {
    static NSString * const names[] = {@"sidebar", @"library", @"browse", @"shorts", @"search",
                                       @"local", @"settings", @"detail", @"comments", @"about", @"interval"};
    return names[page];
}

static NSArray *destinations(void) {
    return [NSArray arrayWithObjects:@"Home", Channels, @"Shorts", @"Search", @"Library", nil];
}

@interface TLPage : UITableViewController <TLJobDelegate, TLPlayerDelegate, UISearchBarDelegate, UIAlertViewDelegate> {
    Page page;
    NSString *input, *token, *query;
    NSMutableDictionary *video;
    NSArray *items;
    TLVideoPage *currentPage;
    NSMutableArray *previousPages;
    NSMutableDictionary *images, *loading;
    NSMutableArray *imageOrder;
    TLJob *request, *playback;
    TLPlayer *player;
    UIImageView *poster;
    UISearchBar *search;
    BOOL searchIncludesShorts;
    UIButton *play;
    TLStream *prepared;
    UIActivityIndicatorView *spinner, *playSpinner;
    UILabel *message;
    UIButton *retryButton;
    UILabel *titleLabel, *subtitleLabel, *descriptionLabel;
    UIPopoverController *popover;
    BOOL retry, visible, starting, playWhenReady, firstAppearance, unavailable, loadingPage;
    BOOL loop, replay;
    BOOL showingRecent, retried, hiddenPlayback, offerLower;
}
- (id)initWithPage:(Page)kind title:(NSString *)title value:(NSString *)value;
- (id)initVideo:(NSDictionary *)item;
- (BOOL)isVideo;
- (void)resetLoop;
- (void)resetPlayback;
- (TLPlayer *)player;
- (NSString *)videoTitle;
- (NSString *)videoChannel;
- (UIImage *)videoThumbnail;
@end

@interface TLApp : NSObject <UIApplicationDelegate> {
    UIWindow *window;
    UINavigationController *navigation, *sidebar;
    UIViewController *container;
    TLPage *activePage;
    UIView *nowPlaying;
    UIButton *pauseButton, *closeButton, *returnButton;
    UIImageView *miniThumbnail;
    UILabel *miniTitle, *miniChannel;
    UIViewController *currentPanel;
    CGFloat reservedHeight;
    BOOL backgrounded;
}
- (void)open:(TLPage *)page;
- (void)selectDestination:(NSUInteger)index;
- (void)activatePage:(TLPage *)page;
- (void)endPage:(TLPage *)page;
- (void)showPanel:(UIViewController *)panel;
- (void)hidePanel:(UIViewController *)panel;
- (void)refreshPlayback;
- (BOOL)backgrounded;
- (UIView *)playerHost;
@end

static TLApp *app(void) {
    return (TLApp *)[[UIApplication sharedApplication] delegate];
}

static BOOL pad(void) {
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad;
}

static NSString *hardwareModel(void) {
    char machine[64] = {0};
    size_t length = sizeof(machine)-1;
    if (sysctlbyname("hw.machine", machine, &length, NULL, 0)) return [UIDevice currentDevice].model;
    return [NSString stringWithUTF8String:machine];
}

static void logDevice(void) {
    UIDevice *device = [UIDevice currentDevice];
    unsigned long long memory = 0;
    size_t length = sizeof(memory);
    if (sysctlbyname("hw.memsize", &memory, &length, NULL, 0)) {
        unsigned int physical = 0;
        length = sizeof(physical);
        if (!sysctlbyname("hw.physmem", &physical, &length, NULL, 0)) memory = physical;
    }
    UIScreen *screen = [UIScreen mainScreen];
    CGSize size = screen.bounds.size;
    CGFloat scale = [screen respondsToSelector:@selector(scale)] ? screen.scale : 1;
    NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    TLImportantLog(@"launch version=%@ build=%s model=%@ hardware=%@ os=%@ arch=armv%d ramMiB=%llu screen=%dx%d scale=%.1f pad=%d forceHLS=%d",
          version, TL_BUILD_ID, device.model, hardwareModel(), device.systemVersion, __ARM_ARCH,
          memory / 1048576, (int)size.width, (int)size.height, scale, pad(), [defaults() boolForKey:@"ForceHLS"]);
}

static UIImage *tabImage(NSString *title) {
    NSString *name = [@"Tab" stringByAppendingString:title];
    UIImage *image = [UIImage imageNamed:[name stringByAppendingString:@".png"]];
    if (!image) {
        NSString *path = [[NSBundle mainBundle] pathForResource:name ofType:@"png"];
        if (path) image = [UIImage imageWithContentsOfFile:path];
        TLLog(@"tab icon %@ fallback=%d bundled=%d", name, image != nil, path != nil);
    }
    if (!image) TLImportantLog(@"tab icon %@ missing or undecodable", name);
    return image;
}

@interface TLPage ()
- (void)buildDetail;
- (void)layoutDetail;
- (void)clearImages;
- (void)resolve;
- (void)thumbnail:(NSString *)key;
- (void)cancelRequest;
- (void)loadIfNeeded;
- (void)showStatus:(NSString *)text loading:(BOOL)loadingNow retry:(BOOL)canRetry;
- (void)resetPlayback;
- (void)startPrepared;
- (void)updatePlayTitle;
- (void)showRecentSearches;
- (void)start;
- (NSString *)settingKey:(NSString *)item;
@end

@implementation TLPage
- (id)initWithPage:(Page)kind title:(NSString *)title value:(NSString *)value {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        page = kind;
        self.title = title;
        input = [value copy];
        images = [[NSMutableDictionary alloc] init];
        loading = [[NSMutableDictionary alloc] init];
        imageOrder = [[NSMutableArray alloc] init];
        previousPages = [[NSMutableArray alloc] init];
    }
    return self;
}

- (id)initVideo:(NSDictionary *)item {
    if ((self = [self initWithPage:Detail title:@"Video" value:[item objectForKey:@"id"]])) {
        self.hidesBottomBarWhenPushed = !pad();
        video = [item mutableCopy];
        firstAppearance = YES;
    }
    return self;
}

- (void)dealloc {
    search.delegate = nil;
    [input release];
    [query release];
    [token release];
    [video release];
    [items release];
    [currentPage release];
    [previousPages release];
    [images release];
    [loading release];
    [imageOrder release];
    [prepared release];
    [request cancel];
    [request release];
    [playback cancel];
    [playback release];
    [player stop];
    [player release];
    [popover release];
    [super dealloc];
}

- (void)setItems:(NSArray *)list {
    [list retain];
    [items release];
    items = list;
    if ([self isViewLoaded]) [self.tableView reloadData];
}

- (void)cancelRequest {
    [request cancel];
    [request release];
    request = nil;
    loadingPage = NO;
    [self showStatus:nil loading:NO retry:NO];
}

- (void)resetPages {
    [previousPages removeAllObjects];
    [currentPage release];
    currentPage = nil;
}

- (void)showPage:(TLVideoPage *)batch forward:(BOOL)forward {
    BOOL changingPage = currentPage != nil;
    if (forward && currentPage) {
        [previousPages addObject:currentPage];
        if ([previousPages count] > 3) [previousPages removeObjectAtIndex:0];
    }
    [batch retain];
    [currentPage release];
    currentPage = batch;
    if (changingPage) [self clearImages];
    [self setItems:[batch items]];
    if (page == Detail && poster.image == placeholder()) [self thumbnail:input];
    if (changingPage && page == Detail && [self.tableView numberOfRowsInSection:1]) {
        [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]
                              atScrollPosition:UITableViewScrollPositionTop animated:NO];
    } else if (page != Detail) [self.tableView setContentOffset:CGPointZero animated:NO];
}

- (void)loadNextPage {
    if (request || ![currentPage hasNext]) return;
    TLVideoPage *local = [currentPage nextLocalPage];
    if (local) {
        [self showPage:local forward:YES];
        return;
    }
    NSMutableSet *excluded = [NSMutableSet set];
    for (TLVideoPage *batch in previousPages)
        for (NSDictionary *item in [batch items]) [excluded addObject:[item objectForKey:@"id"]];
    for (NSDictionary *item in items) [excluded addObject:[item objectForKey:@"id"]];
    TLAction action = page == Detail ? TLRelated : page == Search ? TLSearch : page == Shorts ? TLShorts : TLFeed;
    loadingPage = YES;
    request = [[TLJob nextPage:action input:input continuation:currentPage.continuation
                    excluding:excluded delegate:self] retain];
    [self.tableView reloadData];
}

- (void)previousPage {
    if (![previousPages count]) return;
    [self cancelRequest];
    TLVideoPage *batch = [[[previousPages lastObject] retain] autorelease];
    [previousPages removeLastObject];
    [self showPage:batch forward:NO];
}

- (BOOL)isPrevious:(NSIndexPath *)path {
    return [previousPages count] && path.row == 0 && (page != Detail || path.section == 1);
}

- (BOOL)isMore:(NSIndexPath *)path {
    return [currentPage hasNext] && (page != Detail || path.section == 1) &&
           path.row == (NSInteger)[items count] + ([previousPages count] ? 1 : 0);
}

- (id)itemAtPath:(NSIndexPath *)path {
    NSInteger row = path.row - ([previousPages count] ? 1 : 0);
    if (row < 0 || (NSUInteger)row >= [items count]) return nil;
    return [items objectAtIndex:row];
}

- (void)showStatus:(NSString *)text loading:(BOOL)loadingNow retry:(BOOL)canRetry {
    if (page == Detail || ![self isViewLoaded]) return;
    if (!text) {
        [spinner stopAnimating];
        message.hidden = YES;
        retryButton.hidden = YES;
        return;
    }
    if (!spinner) {
        spinner = [[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
        message = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        message.textAlignment = UITextAlignmentCenter;
        message.font = [UIFont systemFontOfSize:15];
        message.textColor = [UIColor grayColor];
        message.backgroundColor = [UIColor clearColor];
        retryButton = [UIButton buttonWithType:UIButtonTypeRoundedRect];
        [retryButton setTitle:@"Retry" forState:UIControlStateNormal];
        [retryButton addTarget:self action:@selector(retryList) forControlEvents:UIControlEventTouchUpInside];
        [self.tableView addSubview:spinner];
        [self.tableView addSubview:message];
        [self.tableView addSubview:retryButton];
    }
    CGRect bounds = self.tableView.bounds;
    CGFloat x = CGRectGetMidX(bounds), y = CGRectGetMidY(bounds);
    spinner.center = CGPointMake(x, y - 16);
    message.frame = CGRectMake(bounds.origin.x, y + (loadingNow ? 4 : -22), bounds.size.width, 24);
    retryButton.frame = CGRectMake(x - 45, y + 10, 90, 40);
    message.hidden = NO;
    message.text = text;
    retryButton.hidden = !canRetry;
    if (loadingNow) [spinner startAnimating];
    else [spinner stopAnimating];
}

- (void)retryList {
    [self resetPages];
    [self setItems:nil];
    [self loadIfNeeded];
}

- (void)load:(TLAction)action value:(NSString *)value {
    [self cancelRequest];
    [self resetPages];
    if (action == TLSearch) {
        searchIncludesShorts = [defaults() boolForKey:@"ShowShortsInSearch"];
        [self clearImages];
        [self setItems:nil];
    }
    request = [[TLJob start:action input:value delegate:self] retain];
    [self showStatus:@"Loading\u2026" loading:YES retry:NO];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = 72;
    if (page == Menu || page == Library) {
        self.tableView.rowHeight = 48;
        [self setItems:page == Menu ? destinations() : [NSArray arrayWithObjects:History, Later, @"Settings", nil]];
    } else if (page == Settings) {
        self.tableView.rowHeight = 52;
        NSMutableArray *rows = [NSMutableArray arrayWithObject:@"Start Automatically"];
        if ([MPMoviePlayerController instancesRespondToSelector:@selector(view)]) {
            [rows addObject:@"Start in Fullscreen"];
            [rows addObject:@"Fullscreen Player"];
        }
        if (TLBackgroundSupported()) [rows addObject:@"Background Playback"];
        [rows addObjectsFromArray:[NSArray arrayWithObjects:@"Show Shorts in Search", @"Skip Interval", @"Force HLS (144p\u2013360p)",
                                  @"Diagnostic Log", @"Advanced", @"About", nil]];
        [self setItems:rows];
    } else if (page == Interval) {
        self.tableView.rowHeight = 44;
        [self setItems:[NSArray arrayWithObjects:@"5 seconds", @"10 seconds", @"15 seconds", @"30 seconds", @"60 seconds", nil]];
    } else if (page == About) {
        self.tableView.rowHeight = 52;
        NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        NSString *revision = [NSString stringWithUTF8String:TL_BUILD_ID];
        if (![revision length]) revision = @"local";
        if ([revision length] > 7) revision = [revision substringToIndex:7];
        [self setItems:[NSArray arrayWithObjects:
            [NSArray arrayWithObjects:@"Version", [NSString stringWithFormat:@"%@ (%@)", version, revision], nil],
            [NSArray arrayWithObjects:@"Author", @"Samcejko", nil],
            [NSArray arrayWithObjects:@"Maintainer", @"minhtridotnet", nil],
            [NSArray arrayWithObjects:@"Root Certificates", [NSString stringWithFormat:@"%lu", (unsigned long)[TLHTTP rootCertificateCount]], nil],
            [NSArray arrayWithObjects:@"Device", [NSString stringWithFormat:@"%@ - %@", hardwareModel(),
                                   TLSystemName([UIDevice currentDevice].systemVersion)], nil], nil]];
    } else if (page == Search) {
        search = [[[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width - 16, 34)] autorelease];
        search.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        search.text = query;
        search.delegate = self;
        search.placeholder = @"Search YouTube";
        self.navigationItem.titleView = search;
        if (![query length]) [self showRecentSearches];
    } else if (page == Detail) {
        [self buildDetail];
    } else if (page == Browse && [input isEqualToString:@"FEwhat_to_watch"]) {
        self.navigationItem.title = @"Tubie Lite";
        self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Trending"
            style:UIBarButtonItemStyleBordered target:self action:@selector(showTrending)] autorelease];
    }
    if (pad()) [self loadIfNeeded];
}

- (void)showTrending {
    [app() open:[[[TLPage alloc] initWithPage:Browse title:@"Trending" value:@"FEtrending"] autorelease]];
}

- (void)loadIfNeeded {
    if (request || items) return;
    if (page == Browse) [self load:TLFeed value:input];
    else if (page == Shorts) [self load:TLShorts value:@"#shorts"];
    else if (page == Comments) [self load:TLComments value:input];
    else if (page == Detail) [self load:TLDetail value:input];
    else if (page == Search && [query length]) [self load:TLSearch value:query];
}

- (BOOL)isVideo {
    return page == Detail;
}

- (UIView *)playerHost {
    return [app() playerHost];
}

- (TLPlayer *)player {
    return player;
}

- (NSString *)videoTitle {
    return titleLabel.text ?: input;
}

- (NSString *)videoChannel {
    return [video objectForKey:@"author"];
}

- (UIImage *)videoThumbnail {
    return poster.image ?: placeholder();
}

- (void)resetLoop {
    loop = NO;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    visible = YES;
    if (page != Menu) [app() showPanel:self];
    TLLog(@"screen appear page=%@", pageName(page));
    if (page == Local) [self setItems:library(input)];
    else if (page == Settings) [self.tableView reloadData];
    else if (page == Search && ![search.text length]) [self showRecentSearches];
    else if (page == Search && [query length] && searchIncludesShorts != [defaults() boolForKey:@"ShowShortsInSearch"])
        [self load:TLSearch value:query];
    else if (page == Detail) {
        [self layoutDetail];
        if (hiddenPlayback) {
            hiddenPlayback = NO;
            [self.tableView setContentOffset:CGPointZero animated:NO];
        }
        if (!playback && !prepared && !starting && !unavailable && !replay) [self resolve];
    }
    [self loadIfNeeded];
    if (items && page != Local) [self.tableView reloadData];
    if (page == Detail && !poster.image) poster.image = placeholder();
    if (page == Detail && poster.image == placeholder()) [self thumbnail:input];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (page != Menu) [app() showPanel:self];
    if (!firstAppearance) return;
    firstAppearance = NO;
    if (!starting && !unavailable && [defaults() boolForKey:@"Autoplay"]) [self start];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if ([player usingSystemFullscreen] && self.navigationController.topViewController == self &&
        (!self.tabBarController || self.tabBarController.selectedViewController == self.navigationController)) return;
    visible = NO;
    [app() hidePanel:self];
    TLLog(@"screen leave page=%@", pageName(page));
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self cancelRequest];
    [search resignFirstResponder];
    [popover dismissPopoverAnimated:NO];
    if (page == Detail && starting && TLBackgroundEnabled()) {
        hiddenPlayback = YES;
        [player collapse];
    } else if (page == Detail) [self resetPlayback];
    [self clearImages];
}

- (void)viewDidUnload {
    [super viewDidUnload];
    [app() hidePanel:self];
    [self resetPlayback];
    [player release];
    player = nil;
    poster = nil;
    play = nil;
    playSpinner = nil;
    spinner = nil;
    message = nil;
    retryButton = nil;
    titleLabel = nil;
    subtitleLabel = nil;
    descriptionLabel = nil;
    if (search) {
        search.delegate = nil;
        self.navigationItem.titleView = nil;
        search = nil;
    }
}

- (void)clearImages {
    for (TLJob *job in [loading allValues]) [job cancel];
    [loading removeAllObjects];
    [images removeAllObjects];
    [imageOrder removeAllObjects];
    if ([self isViewLoaded]) {
        for (UITableViewCell *cell in [self.tableView visibleCells]) cell.imageView.image = nil;
    }
}

- (void)didReceiveMemoryWarning {
    TLImportantLog(@"memory warning page=%@ visible=%d", pageName(page), visible);
    [TLHTTP clearIdleConnections];
    [player clearConnections];
    [self clearImages];
    if (!starting && !visible) poster.image = nil;
    if (!visible && (page == Browse || page == Shorts || page == Search || page == Comments)) {
        [self cancelRequest];
        [self resetPages];
        [items release];
        items = nil;
        if ([self isViewLoaded]) [self.tableView reloadData];
    }
    if (!starting) [super didReceiveMemoryWarning];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return pad() || orientation != UIInterfaceOrientationPortraitUpsideDown;
}

- (void)showRecentSearches {
    showingRecent = YES;
    [self setItems:library(RecentSearches)];
}

// The 5.1 SDK exposes the return-key setting on UITextField.
static UITextField *searchFieldInView(UIView *view) {
    if ([view isKindOfClass:[UITextField class]]) return (UITextField *)view;
    for (UIView *child in view.subviews) {
        UITextField *field = searchFieldInView(child);
        if (field) return field;
    }
    return nil;
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)bar {
    UITextField *field = searchFieldInView(bar);
    field.enablesReturnKeyAutomatically = NO;
}

- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [query release];
    query = nil;
    [self cancelRequest];
    [self resetPages];
    [self clearImages];
    if (![[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
        [self showRecentSearches];
        return;
    }
    showingRecent = NO;
    [self setItems:nil];
    if ([text length] > 1) [self performSelector:@selector(suggest) withObject:nil afterDelay:0.4];
}

- (void)suggest {
    [self load:TLSuggest value:search.text];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)bar {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [bar resignFirstResponder];
    NSString *term = [bar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![term length]) return;
    showingRecent = NO;
    [query release];
    query = [term copy];
    bar.text = query;
    [defaults() setObject:TLRecentSearches(library(RecentSearches), query) forKey:RecentSearches];
    [self load:TLSearch value:query];
}

- (void)buildDetail {
    UIView *header = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 320)] autorelease];
    player = [[TLPlayer alloc] initWithFrame:CGRectMake(0, 0, 320, 180)];
    player.backgroundColor = [UIColor blackColor];
    player.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:player];
    poster = [[[UIImageView alloc] initWithFrame:player.frame] autorelease];
    poster.contentMode = UIViewContentModeScaleAspectFill;
    poster.clipsToBounds = YES;
    poster.image = placeholder();
    [header addSubview:poster];
    [self thumbnail:input];
    play = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    play.frame = CGRectMake(75, 68, 170, 44);
    play.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                             UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [play addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:play];
    play.hidden = !prepared && !unavailable && !replay;
    [self updatePlayTitle];
    playSpinner = [[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge] autorelease];
    playSpinner.backgroundColor = [UIColor clearColor];
    playSpinner.opaque = NO;
    [header addSubview:playSpinner];
    if (!prepared && !unavailable && !replay) [playSpinner startAnimating];
    titleLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    titleLabel.numberOfLines = 0;
    titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [header addSubview:titleLabel];
    subtitleLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    subtitleLabel.font = [UIFont systemFontOfSize:14];
    subtitleLabel.textColor = [UIColor grayColor];
    [header addSubview:subtitleLabel];
    descriptionLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    descriptionLabel.font = [UIFont systemFontOfSize:14];
    descriptionLabel.numberOfLines = 0;
    [header addSubview:descriptionLabel];
    self.tableView.tableHeaderView = header;
    self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Actions"
        style:UIBarButtonItemStyleBordered target:self action:@selector(actions)] autorelease];
    [self layoutDetail];
    if (pad() && !playback && !prepared && !unavailable && !replay) [self resolve];
}

- (void)layoutDetail {
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    CGFloat height = MIN(width * 9/16, pad() ? 400 : 240);
    [player refreshInlineFrame:CGRectMake(0, 0, width, height)];
    poster.frame = CGRectMake(0, 0, width, height);
    play.center = CGPointMake(width/2, height/2);
    playSpinner.center = play.center;
    titleLabel.text = [video objectForKey:@"title"] ?: input;
    subtitleLabel.text = TLVideoSubtitle(video);
    descriptionLabel.text = [video objectForKey:@"description"];
    for (UILabel *label in [NSArray arrayWithObjects:titleLabel, subtitleLabel, descriptionLabel, nil]) {
        if (![label.text length]) {
            label.frame = CGRectZero;
            continue;
        }
        height += label == subtitleLabel ? 4 : 10;
        CGSize size = [label.text sizeWithFont:label.font constrainedToSize:CGSizeMake(width-24, 10000) lineBreakMode:UILineBreakModeWordWrap];
        label.frame = CGRectMake(12, height, width-24, size.height);
        height += size.height;
    }
    header.frame = CGRectMake(0, 0, width, height+12);
    self.tableView.tableHeaderView = header;
}

- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)old {
    if (page == Detail) [self layoutDetail];
    if (page != Menu) [app() refreshPlayback];
    if (page == Comments) [self.tableView reloadData];
    if (message && !message.hidden) [self showStatus:message.text loading:[spinner isAnimating] retry:!retryButton.hidden];
}

- (BOOL)containsItemIn:(NSString *)key field:(NSString *)field {
    NSString *value = [video objectForKey:field];
    if (![value length]) return NO;
    for (NSDictionary *item in library(key))
        if ([[item objectForKey:field] isEqual:value]) return YES;
    return NO;
}

- (void)actions {
    NSArray *titles = [NSArray arrayWithObjects:
        [self containsItemIn:Later field:@"id"] ? @"Watch Later ?" : @"Watch Later",
        [self containsItemIn:Channels field:@"channel"] ? @"Subscribe ?" : @"Subscribe",
        [player statsVisible] ? @"Stats for Nerds ?" : @"Stats for Nerds",
        loop ? @"Loop ?" : @"Loop", nil];
    if (pad()) {
        if (!popover) {
            UIViewController *content = [[[UIViewController alloc] init] autorelease];
            content.view.backgroundColor = [UIColor whiteColor];
            for (NSUInteger i = 0; i < [titles count]; i++) {
                UIButton *button = [UIButton buttonWithType:UIButtonTypeRoundedRect];
                button.tag = i;
                button.frame = CGRectMake(10, 10 + i*46, 220, 40);
                [button addTarget:self action:@selector(popoverAction:) forControlEvents:UIControlEventTouchUpInside];
                [content.view addSubview:button];
            }
            popover = [[UIPopoverController alloc] initWithContentViewController:content];
            popover.popoverContentSize = CGSizeMake(240, 200);
        }
        for (UIButton *button in popover.contentViewController.view.subviews)
            if ([button isKindOfClass:[UIButton class]])
                [button setTitle:[titles objectAtIndex:button.tag] forState:UIControlStateNormal];
        [popover presentPopoverFromBarButtonItem:self.navigationItem.rightBarButtonItem
               permittedArrowDirections:UIPopoverArrowDirectionAny animated:YES];
        return;
    }
    UIActionSheet *menu = [[[UIActionSheet alloc] initWithTitle:nil delegate:(id)self cancelButtonTitle:nil
        destructiveButtonTitle:nil otherButtonTitles:nil] autorelease];
    for (NSString *title in titles) [menu addButtonWithTitle:title];
    menu.cancelButtonIndex = [menu addButtonWithTitle:@"Cancel"];
    [menu showInView:self.navigationController.view];
}

- (void)popoverAction:(UIButton *)button {
    [popover dismissPopoverAnimated:NO];
    [self actionSheet:nil clickedButtonAtIndex:button.tag];
}

- (void)actionSheet:(UIActionSheet *)menu clickedButtonAtIndex:(NSInteger)index {
    if (index == 0) save(Later, video, YES);
    else if (index == 1) {
        if ([[video objectForKey:@"channel"] length]) save(Channels, video, YES);
        else alert(@"Channel information is unavailable.");
    } else if (index == 2) [player showStats];
    else if (index == 3) loop = !loop;
}

- (void)updatePlayTitle {
    NSString *title = @"Play";
    if (offerLower) title = @"Try lower quality";
    else if (replay) title = @"Replay";
    else if (unavailable) title = @"Retry";
    [play setTitle:title forState:UIControlStateNormal];
}

- (void)resetPlayback {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(restartLoop) object:nil];
    [app() endPage:self];
    hiddenPlayback = NO;
    [playback cancel];
    [playback release];
    playback = nil;
    [player stop];
    starting = NO;
    playWhenReady = NO;
    [playSpinner stopAnimating];
    poster.hidden = NO;
    play.hidden = NO;
    [self updatePlayTitle];
}

- (void)start {
    if (starting) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPreloadError) object:nil];
    [app() activatePage:self];
    replay = NO;
    retry = offerLower;
    retried = offerLower;
    offerLower = NO;
    if (prepared && prepared.requestedHeight != TLResolution()) {
        retry = retried = NO;
        [prepared release];
        prepared = nil;
    }
    if (retry || !prepared || prepared.expires <= [NSDate timeIntervalSinceReferenceDate] + 10) {
        playWhenReady = YES;
        [self resolve];
    } else [self startPrepared];
}

- (void)resolve {
    if (playback) return;
    unavailable = NO;
    BOOL live = [[video objectForKey:@"duration"] isEqualToString:@"Live"];
    playback = [[TLJob play:input live:live retry:retry candidates:retry ? prepared.alternatives : nil delegate:self] retain];
    [prepared release];
    prepared = nil;
    play.hidden = YES;
    [playSpinner startAnimating];
}

- (void)startPrepared {
    starting = YES;
    playWhenReady = NO;
    play.hidden = YES;
    poster.hidden = YES;
    [playSpinner startAnimating];
    retry = prepared.variant != nil;
    BOOL started = [player start:prepared video:input delegate:self];
    if (!started) [self playbackEnded:TLPlaybackError];
}

- (void)playbackStateChanged {
    [app() refreshPlayback];
}

- (void)playbackReady {
    [playSpinner stopAnimating];
    save(History, video, NO);
}

- (void)restartLoop {
    if (loop && replay && visible && ![app() backgrounded]) [self start];
}

- (void)showPreloadError {
    if (!visible || starting || [app() backgrounded]) return;
    if (offerLower)
        playbackAlert(@"Playback ended before the video was ready. Tap Try lower quality to try another stream.");
    else if (unavailable)
        playbackAlert(@"Playback ended before the video was ready. Tap Retry to try again.");
}

- (void)playbackEnded:(TLPlaybackOutcome)outcome {
    BOOL error = outcome == TLPlaybackError;
    if (error) TLRejectStream(input, prepared, TLBadVideo);
    BOOL repair = [prepared.client isEqualToString:@"TubeRepair"];
    BOOL hasRepair = !repair && [[defaults() stringForKey:@"TubeRepairURL"] length];
    if (outcome == TLPreloadExit) {
        NSArray *lower = retried ? nil : TLLowerVariants(prepared);
        offerLower = [lower count] > 0;
        error = !offerLower;
        if (offerLower) {
            prepared.alternatives = lower;
            TLImportantLog(@"legacy preload exit lower quality available=%lu", (unsigned long)[lower count]);
        }
    }
    replay = outcome == TLCompleted;
    starting = NO;
    [playSpinner stopAnimating];
    poster.hidden = NO;
    if (!poster.image) poster.image = placeholder();
    play.hidden = NO;
    [self updatePlayTitle];
    if (replay && loop && visible && ![app() backgrounded]) {
        [self performSelector:@selector(restartLoop) withObject:nil afterDelay:0];
    } else if (outcome == TLPlaybackError && visible && ![app() backgrounded] &&
               ((!retried && ([prepared.alternatives count] || (!retry && !repair && ![defaults() boolForKey:@"ForceHLS"]))) ||
                hasRepair)) {
        if (retried || (retry && ![prepared.alternatives count])) prepared.alternatives = [NSArray array];
        retried = retry = YES;
        playWhenReady = YES;
        TLImportantLog(@"player retrying with %@",
                       prepared.alternatives && ![prepared.alternatives count] ? @"TubeRepair" : @"HLS");
        [self resolve];
    } else if (error) {
        unavailable = YES;
        [prepared release];
        prepared = nil;
        [play setTitle:@"Retry" forState:UIControlStateNormal];
        if (visible && ![app() backgrounded] && outcome != TLPreloadExit)
            playbackAlert(@"The video could not be loaded. Please try again.");
    }
    if (!playWhenReady) [app() endPage:self];
    if (outcome == TLPreloadExit) {
        // Let the 3.1 fullscreen window dismiss before presenting the alert.
        [self performSelector:@selector(showPreloadError) withObject:nil afterDelay:0.25];
    }
}

- (void)job:(TLJob *)job finished:(id)result {
    if (job.action == TLThumbnail) {
        [loading removeObjectForKey:job.input];
        UIImage *image = result ? [UIImage imageWithData:result] : nil;
        if (page == Detail && [job.input isEqualToString:input]) {
            poster.image = image ?: placeholder();
            [app() refreshPlayback];
        }
        if (!image && result) TLImportantLog(@"thumbnail decode failed video=%@", job.input);
        if ([imageOrder count] >= 8) {
            [images removeObjectForKey:[imageOrder objectAtIndex:0]];
            [imageOrder removeObjectAtIndex:0];
        }
        [imageOrder addObject:job.input];
        [images setObject:image ?: (id)[NSNull null] forKey:job.input];
        for (UITableViewCell *cell in [self.tableView visibleCells]) {
            NSIndexPath *path = [self.tableView indexPathForCell:cell];
            if (!path || (page == Detail && path.section == 0)) continue;
            id item = [self itemAtPath:path];
            if (![item isKindOfClass:[NSDictionary class]] || [input isEqualToString:Channels]) continue;
            NSString *key = [item objectForKey:@"id"];
            if ([key isEqual:job.input]) cell.imageView.image = image ?: placeholder();
            else if (!cell.imageView.image || cell.imageView.image == placeholder()) [self thumbnail:key];
        }
        return;
    }
    if (job == playback) {
        int failure = job.playbackFailure;
        [playback release];
        playback = nil;
        prepared = [result retain];
        if (prepared) {
            TLImportantLog(@"stream selected video=%@ client=%@ format=%@", input, prepared.client, prepared.format);
            if ([prepared.duration length]) {
                [video setObject:prepared.duration forKey:@"duration"];
                [self layoutDetail];
            }
        }
        if (prepared && playWhenReady && visible && ![app() backgrounded]) [self startPrepared];
        else {
            if (playWhenReady) [self resetPlayback];
            [playSpinner stopAnimating];
            play.hidden = NO;
            [play setTitle:prepared ? @"Play" : @"Retry" forState:UIControlStateNormal];
            if (!prepared) {
                unavailable = YES;
                TLImportantLog(@"stream unavailable video=%@ reason=%s", input, failure ? TLPairResult(failure) : "no compatible rendition");
                NSString *reason = failure ?
                    [NSString stringWithFormat:@"Unable to play this video (%s).", TLPairResult(failure)] :
                    @"No compatible video with sound is available. Please try again.";
                if (failure == TLBadProfile)
                    reason = @"This video uses an H.264 profile this device doesn\u2019t support.";
                if (failure == TLQualityUnavailable)
                    reason = [NSString stringWithFormat:@"%dp is unavailable for this video.", TLResolution()];
                if (visible && ![app() backgrounded]) playbackAlert(reason);
                playWhenReady = NO;
            }
        }
        return;
    }
    if (job != request) return;
    TLAction action = job.action;
    [request release];
    request = nil;
    [self showStatus:nil loading:NO retry:NO];
    if (loadingPage) {
        loadingPage = NO;
        if (!result) {
            [self.tableView reloadData];
            alert(@"Could not load more videos. Tap Load more\u2026 to retry.");
        } else if (![[result items] count] && ![result hasNext]) {
            [self showPage:[currentPage pageWithoutContinuation] forward:NO];
        } else [self showPage:result forward:YES];
        return;
    }
    if (page == Detail) {
        for (NSString *key in [NSArray arrayWithObjects:@"title", @"author", @"description", @"channel", nil])
            if ([[result objectForKey:key] length]) [video setObject:[result objectForKey:key] forKey:key];
        [token release];
        token = [[result objectForKey:@"comments"] copy];
        [self layoutDetail];
        [app() refreshPlayback];
        [self showPage:[result objectForKey:@"related"] forward:NO];
    } else {
        if (action == TLFeed || action == TLSearch || action == TLShorts) [self showPage:result forward:NO];
        else [self setItems:result];
        if (![items count] && ![currentPage hasNext] && action != TLSuggest) {
            NSString *text = !result ? @"Could not load" : page == Comments ? @"No comments available" : @"No videos available";
            [self showStatus:text loading:NO retry:YES];
        }
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    return page == Detail ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if (page == Detail && section == 0) return 1;
    if (showingRecent && [items count]) return [items count]+1;
    return [items count] + ([previousPages count] ? 1 : 0) + ([currentPage hasNext] ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if (showingRecent && [items count]) return @"Recent searches";
    return page == Detail && section == 1 && ([items count] || [currentPage hasNext]) ? @"Related videos" : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)path {
    if ((page == Detail && path.section == 0) || showingRecent || [self isPrevious:path] || [self isMore:path]) return 44;
    if (page == Search && [[self itemAtPath:path] isKindOfClass:[NSString class]]) return 44;
    if (page != Comments) return table.rowHeight;
    NSString *text = [[items objectAtIndex:path.row] objectForKey:@"text"];
    CGFloat width = MAX(1, table.bounds.size.width-30);
    CGSize size = [text sizeWithFont:[UIFont systemFontOfSize:15] constrainedToSize:CGSizeMake(width, 1000000)
                       lineBreakMode:UILineBreakModeWordWrap];
    return ceil(size.height) + 46;
}

- (void)thumbnail:(NSString *)key {
    if ((!visible && !pad()) || !key) return;
    if ([loading count] >= 2 || [loading objectForKey:key] || [images objectForKey:key]) return;
    [loading setObject:[TLJob start:TLThumbnail input:key delegate:self] forKey:key];
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    if (page == Comments) {
        UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"comment"];
        if (!cell) {
            cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"comment"] autorelease];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UILabel *author = [[[UILabel alloc] initWithFrame:CGRectMake(15, 8, table.bounds.size.width-30, 19)] autorelease];
            author.tag = 11;
            author.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            author.font = [UIFont boldSystemFontOfSize:14];
            author.textColor = [UIColor colorWithRed:0.23 green:0.54 blue:0.82 alpha:1];
            [cell.contentView addSubview:author];
            UILabel *body = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
            body.tag = 10;
            body.numberOfLines = 0;
            body.font = [UIFont systemFontOfSize:15];
            body.lineBreakMode = UILineBreakModeWordWrap;
            body.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            [cell.contentView addSubview:body];
        }
        NSDictionary *comment = [items objectAtIndex:path.row];
        UILabel *body = (UILabel *)[cell.contentView viewWithTag:10];
        CGFloat height = [self tableView:table heightForRowAtIndexPath:path];
        body.frame = CGRectMake(15, 31, MAX(1, table.bounds.size.width-30), height-41);
        body.text = [comment objectForKey:@"text"];
        UILabel *author = (UILabel *)[cell.contentView viewWithTag:11];
        author.text = [comment objectForKey:@"author"];
        return cell;
    }
    if (page == About) {
        UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"about"];
        if (!cell) {
            cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"about"] autorelease];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.font = [UIFont boldSystemFontOfSize:17];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.textAlignment = UITextAlignmentRight;
            cell.detailTextLabel.numberOfLines = 2;
            cell.detailTextLabel.lineBreakMode = UILineBreakModeWordWrap;
        }
        NSArray *entry = [items objectAtIndex:path.row];
        cell.textLabel.text = [entry objectAtIndex:0];
        cell.detailTextLabel.text = [entry objectAtIndex:1];
        return cell;
    }
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"row"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"row"] autorelease];
    BOOL heading = page == Library || page == Settings || page == Interval || (page == Detail && path.section == 0);
    cell.textLabel.font = heading ? [UIFont boldSystemFontOfSize:17] : [UIFont systemFontOfSize:15];
    cell.textLabel.numberOfLines = 2;
    cell.textLabel.textAlignment = UITextAlignmentLeft;
    cell.textLabel.textColor = [UIColor blackColor];
    cell.detailTextLabel.text = nil;
    cell.imageView.image = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleBlue;
    if (page == Detail && path.section == 0) {
        cell.textLabel.text = [token length] ? @"Comments" : (request && !loadingPage) ? @"Comment" : @"Comments unavailable";
        if ([token length]) cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        else cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (showingRecent && path.row == (NSInteger)[items count]) {
        cell.textLabel.text = @"Clear recent searches";
        cell.textLabel.textAlignment = UITextAlignmentCenter;
        cell.textLabel.textColor = [UIColor grayColor];
        return cell;
    }
    if ([self isPrevious:path] || [self isMore:path]) {
        BOOL back = [self isPrevious:path];
        cell.textLabel.text = back ? @"Previous" : loadingPage ? @"Loading\u2026" : @"Load more\u2026";
        cell.textLabel.font = [UIFont boldSystemFontOfSize:16];
        if (!back && loadingPage) cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    id item = [self itemAtPath:path];
    if ([item isKindOfClass:[NSString class]]) {
        cell.textLabel.text = item;
        if (page == Menu || page == Library) cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (page == Interval) {
            if ([item intValue] == [defaults() integerForKey:@"SkipInterval"])
                cell.accessoryType = UITableViewCellAccessoryCheckmark;
        } else if (page == Settings && [item isEqualToString:@"Fullscreen Player"]) {
            UISegmentedControl *mode = [[[UISegmentedControl alloc] initWithItems:
                [NSArray arrayWithObjects:@"System", @"Custom", nil]] autorelease];
            mode.frame = CGRectMake(0, 0, 144, 32);
            mode.selectedSegmentIndex = [defaults() boolForKey:@"CustomFullscreen"] ? 1 : 0;
            [mode addTarget:self action:@selector(changeFullscreen:) forControlEvents:UIControlEventValueChanged];
            cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryView = mode;
        } else if (page == Settings && ([item isEqualToString:@"About"] || [item isEqualToString:@"Diagnostic Log"] ||
                                          [item isEqualToString:@"Advanced"] ||
                                          [item isEqualToString:@"Skip Interval"])) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            if ([item isEqualToString:@"Skip Interval"])
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld seconds", (long)[defaults() integerForKey:@"SkipInterval"]];
        } else if (page == Settings) {
            UISwitch *toggle = [[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
            toggle.tag = path.row;
            toggle.on = [defaults() boolForKey:[self settingKey:item]];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            [toggle addTarget:self action:@selector(change:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
    } else {
        BOOL channel = [input isEqualToString:Channels];
        cell.textLabel.text = [item objectForKey:channel ? @"author" : @"title"];
        if (!channel) {
            cell.detailTextLabel.text = TLVideoSubtitle(item);
            NSString *key = [item objectForKey:@"id"];
            id image = [images objectForKey:key];
            cell.imageView.image = image && image != [NSNull null] ? image : placeholder();
            [self thumbnail:key];
        }
    }
    return cell;
}

- (NSString *)settingKey:(NSString *)item {
    if ([item isEqualToString:@"Start Automatically"]) return @"Autoplay";
    if ([item isEqualToString:@"Start in Fullscreen"]) return @"StartFullscreen";
    if ([item isEqualToString:@"Background Playback"]) return @"BackgroundPlayback";
    if ([item isEqualToString:@"Show Shorts in Search"]) return @"ShowShortsInSearch";
    return @"ForceHLS";
}

- (void)changeFullscreen:(UISegmentedControl *)mode {
    [defaults() setBool:mode.selectedSegmentIndex == 1 forKey:@"CustomFullscreen"];
}

- (void)change:(UISwitch *)toggle {
    NSString *key = [self settingKey:[items objectAtIndex:toggle.tag]];
    [defaults() setBool:toggle.on forKey:key];
    if ([key isEqualToString:@"BackgroundPlayback"]) [app() refreshPlayback];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)index {
    if (index == alertView.cancelButtonIndex) return;
    [defaults() removeObjectForKey:RecentSearches];
    if (showingRecent) [self showRecentSearches];
}

- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return showingRecent && path.row < (NSInteger)[items count];
}

- (void)tableView:(UITableView *)table commitEditingStyle:(UITableViewCellEditingStyle)style
    forRowAtIndexPath:(NSIndexPath *)path {
    if (style != UITableViewCellEditingStyleDelete || ![self tableView:table canEditRowAtIndexPath:path]) return;
    NSMutableArray *recent = [NSMutableArray arrayWithArray:items];
    [recent removeObjectAtIndex:path.row];
    [defaults() setObject:recent forKey:RecentSearches];
    [self showRecentSearches];
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (page == Detail && path.section == 0) {
        if ([token length]) [app() open:[[[TLPage alloc] initWithPage:Comments title:@"Comments" value:token] autorelease]];
        return;
    }
    if (page == Comments) return;
    if (showingRecent && path.row == (NSInteger)[items count]) {
        [search resignFirstResponder];
        UIAlertView *prompt = [[[UIAlertView alloc] initWithTitle:@"Clear recent searches?" message:nil delegate:self
                                               cancelButtonTitle:@"Cancel" otherButtonTitles:@"Clear", nil] autorelease];
        [prompt show];
        return;
    }
    if ([self isPrevious:path]) return [self previousPage];
    if ([self isMore:path]) return [self loadNextPage];
    id item = [self itemAtPath:path];
    if (page == Interval) {
        [defaults() setInteger:[item intValue] forKey:@"SkipInterval"];
        [self.navigationController popViewControllerAnimated:YES];
    } else if (page == Settings && [item isEqualToString:@"Advanced"]) {
        TLAdvanced *advanced = [[[TLAdvanced alloc] init] autorelease];
        [self.navigationController pushViewController:advanced animated:YES];
    } else if (page == Settings && [item isEqualToString:@"Diagnostic Log"]) {
        TLLogViewer *viewer = [[[TLLogViewer alloc] init] autorelease];
        [self.navigationController pushViewController:viewer animated:YES];
    } else if (page == Settings && ([item isEqualToString:@"About"] || [item isEqualToString:@"Skip Interval"])) {
        Page kind = [item isEqualToString:@"About"] ? About : Interval;
        [app() open:[[[TLPage alloc] initWithPage:kind title:item value:nil] autorelease]];
    } else if (page == Menu) {
        [app() selectDestination:path.row];
    } else if (page == Library) {
        Page kind = [item isEqualToString:@"Settings"] ? Settings : Local;
        [app() open:[[[TLPage alloc] initWithPage:kind title:item value:item] autorelease]];
    } else if (page == Search && [item isKindOfClass:[NSString class]]) {
        search.text = item;
        [self searchBarSearchButtonClicked:search];
    } else if ([input isEqualToString:Channels]) {
        [app() open:[[[TLPage alloc] initWithPage:Browse title:[item objectForKey:@"author"] value:[item objectForKey:@"channel"]] autorelease]];
    } else if ([item isKindOfClass:[NSDictionary class]]) {
        [app() open:[[[TLPage alloc] initVideo:item] autorelease]];
    }
}
@end

@interface TLPadContainer : UIViewController
@end

@implementation TLPadContainer
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return YES;
}
@end

@implementation TLApp
- (TLPage *)destination:(NSUInteger)index {
    NSString *title = [destinations() objectAtIndex:index];
    Page kind = Library;
    NSString *value = nil;
    if (index == 0) {
        kind = Browse;
        value = @"FEwhat_to_watch";
    } else if (index == 1) {
        kind = Local;
        value = Channels;
    } else if (index == 2) kind = Shorts;
    else if (index == 3) kind = Search;
    return [[[TLPage alloc] initWithPage:kind title:title value:value] autorelease];
}

- (void)selectDestination:(NSUInteger)index {
    TLPage *page = [self destination:index];
    [navigation setViewControllers:[NSArray arrayWithObject:page] animated:NO];
}

- (void)open:(TLPage *)page {
    UINavigationController *stack = navigation;
    if (!pad()) stack = (UINavigationController *)[(UITabBarController *)container selectedViewController];
    if ([page isVideo]) {
        [activePage resetLoop];
        [activePage resetPlayback];
        for (TLPage *previous in stack.viewControllers)
            if ([previous isKindOfClass:[TLPage class]]) [previous resetLoop];
    }
    [stack pushViewController:page animated:YES];
}

- (UIView *)playerHost {
    return container.view;
}

- (BOOL)backgrounded {
    return backgrounded;
}

- (void)activatePage:(TLPage *)page {
    if (activePage == page) return;
    [activePage resetLoop];
    [activePage resetPlayback];
    activePage = [page retain];
    [self refreshPlayback];
}

- (void)endPage:(TLPage *)page {
    if (page != activePage) return;
    [activePage autorelease];
    activePage = nil;
    [self refreshPlayback];
}

- (void)reserveHeight:(CGFloat)height {
    if (!currentPanel || height == reservedHeight) return;
    CGFloat change = height - reservedHeight;
    reservedHeight = height;
    if ([currentPanel isKindOfClass:[UITableViewController class]]) {
        UITableView *table = [(UITableViewController *)currentPanel tableView];
        UIEdgeInsets inset = table.contentInset;
        inset.bottom += change;
        table.contentInset = inset;
        inset = table.scrollIndicatorInsets;
        inset.bottom += change;
        table.scrollIndicatorInsets = inset;
    } else if ([currentPanel isKindOfClass:[TLLogViewer class]]) {
        [(TLLogViewer *)currentPanel reservePlaybackHeight:height];
    }
}

- (void)showPanel:(UIViewController *)panel {
    if (currentPanel != panel) {
        [self reserveHeight:0];
        currentPanel = panel;
    }
    [self refreshPlayback];
}

- (void)hidePanel:(UIViewController *)panel {
    if (currentPanel != panel) return;
    [self reserveHeight:0];
    currentPanel = nil;
    nowPlaying.hidden = YES;
}

- (void)closePlayback {
    [activePage resetPlayback];
}

- (void)togglePlayback {
    [[activePage player] togglePlay];
}

- (void)returnToVideo {
    if (!activePage) return;
    UINavigationController *stack = activePage.navigationController;
    if (stack) {
        if (!pad()) [(UITabBarController *)container setSelectedViewController:stack];
        [stack popToViewController:activePage animated:YES];
    } else {
        stack = pad() ? navigation : (UINavigationController *)[(UITabBarController *)container selectedViewController];
        [stack pushViewController:activePage animated:YES];
    }
}

- (void)refreshPlayback {
    if (activePage && currentPanel && currentPanel != activePage && !TLBackgroundEnabled()) {
        [activePage resetPlayback];
        return;
    }
    BOOL show = activePage && currentPanel && currentPanel != activePage;
    [self reserveHeight:show ? 52 : 0];
    nowPlaying.hidden = !show;
    if (!show) {
        miniThumbnail.image = nil;
        miniTitle.text = miniChannel.text = nil;
        return;
    }
    if (!nowPlaying) {
        nowPlaying = [[UIView alloc] initWithFrame:CGRectZero];
        nowPlaying.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
        nowPlaying.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
        miniThumbnail = [[[UIImageView alloc] initWithFrame:CGRectMake(4, 3, 60, 45)] autorelease];
        [nowPlaying addSubview:miniThumbnail];
        miniTitle = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        miniChannel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        for (UILabel *label in [NSArray arrayWithObjects:miniTitle, miniChannel, nil]) {
            label.backgroundColor = [UIColor clearColor];
            label.lineBreakMode = UILineBreakModeTailTruncation;
            [nowPlaying addSubview:label];
        }
        miniTitle.font = [UIFont boldSystemFontOfSize:14];
        miniTitle.textColor = [UIColor whiteColor];
        miniChannel.font = [UIFont systemFontOfSize:12];
        miniChannel.textColor = [UIColor lightGrayColor];
        returnButton = [UIButton buttonWithType:UIButtonTypeCustom];
        returnButton.accessibilityLabel = @"Return to video";
        [returnButton addTarget:self action:@selector(returnToVideo) forControlEvents:UIControlEventTouchUpInside];
        [nowPlaying addSubview:returnButton];
        pauseButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [pauseButton addTarget:self action:@selector(togglePlayback) forControlEvents:UIControlEventTouchUpInside];
        [nowPlaying addSubview:pauseButton];
        closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [closeButton addTarget:self action:@selector(closePlayback) forControlEvents:UIControlEventTouchUpInside];
        closeButton.accessibilityLabel = @"Close";
        [closeButton setImage:TLPlaybackIcon(TLCloseIcon) forState:UIControlStateNormal];
        [nowPlaying addSubview:closeButton];
        [container.view addSubview:nowPlaying];
    }
    CGRect bounds = pad() ? navigation.view.frame : [(UITabBarController *)container tabBar].frame;
    CGFloat bottom = pad() ? CGRectGetMaxY(bounds) : CGRectGetMinY(bounds);
    CGFloat width = bounds.size.width;
    nowPlaying.frame = CGRectMake(bounds.origin.x, bottom-52, width, 52);
    miniTitle.frame = CGRectMake(72, 5, MAX(0, width-164), 22);
    miniChannel.frame = CGRectMake(72, 26, MAX(0, width-164), 20);
    returnButton.frame = CGRectMake(0, 0, width-88, 52);
    pauseButton.frame = CGRectMake(width-88, 4, 44, 44);
    closeButton.frame = CGRectMake(width-44, 4, 44, 44);
    miniThumbnail.image = [activePage videoThumbnail];
    miniTitle.text = [activePage videoTitle];
    miniChannel.text = [activePage videoChannel];
    BOOL playing = [[activePage player] playing];
    pauseButton.accessibilityLabel = playing ? @"Pause" : @"Play";
    [pauseButton setImage:TLPlaybackIcon(playing ? TLPauseIcon : TLPlayIcon) forState:UIControlStateNormal];
    [container.view bringSubviewToFront:nowPlaying];
}

- (void)applicationWillResignActive:(UIApplication *)application {
    [[activePage player] willResignActive];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    backgrounded = YES;
    [[activePage player] enterBackground];
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
    backgrounded = NO;
    [[activePage player] becomeActive];
    [self refreshPlayback];
}

- (void)applicationWillTerminate:(UIApplication *)application {
    [activePage resetPlayback];
}

- (void)applicationDidFinishLaunching:(UIApplication *)application {
    [defaults() registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"Autoplay", [NSNumber numberWithInt:10], @"SkipInterval",
        [NSNumber numberWithBool:NO], @"ShowShortsInSearch",
        [NSNumber numberWithBool:pad()], @"CustomFullscreen",
        [NSNumber numberWithBool:TLBackgroundSupported()], @"BackgroundPlayback", nil]];
    logDevice();
    window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    if (pad()) {
        TLPage *menu = [[[TLPage alloc] initWithPage:Menu title:@"Tubie Lite" value:nil] autorelease];
        navigation = [[UINavigationController alloc] initWithRootViewController:[self destination:0]];
        sidebar = [[UINavigationController alloc] initWithRootViewController:menu];
        container = [[TLPadContainer alloc] init];
        CGRect bounds = container.view.bounds;
        sidebar.view.frame = CGRectMake(0, 0, 248, bounds.size.height);
        sidebar.view.autoresizingMask = UIViewAutoresizingFlexibleHeight;
        navigation.view.frame = CGRectMake(248, 0, bounds.size.width-248, bounds.size.height);
        navigation.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [container.view addSubview:sidebar.view];
        [container.view addSubview:navigation.view];
    } else {
        UITabBarController *tabs = [[UITabBarController alloc] init];
        NSMutableArray *stacks = [NSMutableArray arrayWithCapacity:5];
        for (NSUInteger i = 0; i < [destinations() count]; i++) {
            TLPage *page = [self destination:i];
            UINavigationController *stack = [[UINavigationController alloc] initWithRootViewController:page];
            stack.tabBarItem = [[[UITabBarItem alloc] initWithTitle:page.title image:tabImage(page.title) tag:i] autorelease];
            [stacks addObject:stack];
            [stack release];
        }
        tabs.viewControllers = stacks;
        tabs.selectedIndex = 0;
        container = tabs;
    }
    if ([window respondsToSelector:@selector(setRootViewController:)]) window.rootViewController = container;
    else {
        container.view.frame = [[UIScreen mainScreen] applicationFrame];
        container.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [window addSubview:container.view];
    }
    [window makeKeyAndVisible];
}

- (BOOL)application:(UIApplication *)application handleOpenURL:(NSURL *)url {
    NSString *value = [url absoluteString];
    if (![value hasPrefix:@"tubie:watch/"] && ![value hasPrefix:@"tubie:short/"]) return NO;
    NSString *key = [value substringFromIndex:12];
    if (!TLVideoID(key)) return NO;
    NSDictionary *item = [NSDictionary dictionaryWithObjectsAndKeys:key, @"id",
        [NSNumber numberWithBool:[value hasPrefix:@"tubie:short/"]], @"short", nil];
    [self open:[[[TLPage alloc] initVideo:item] autorelease]];
    return YES;
}

- (void)dealloc {
    [[activePage player] stop];
    [activePage release];
    [nowPlaying release];
    [window release];
    [container release];
    [navigation release];
    [sidebar release];
    [super dealloc];
}
@end

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int code = UIApplicationMain(argc, argv, nil, @"TLApp");
    [pool drain];
    return code;
}
