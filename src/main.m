#import "Player.h"
#import "YouTube.h"
#import "Diagnostics.h"
#import "HTTP.h"
#import "Transport.h"
#import "LogViewer.h"
#import "Advanced.h"
#import "Refresh.h"
#include <sys/sysctl.h>
#include <math.h>

#ifndef TL_BUILD_ID
#define TL_BUILD_ID "local"
#endif

static NSString * const RecentSearches = @"recentSearches";
static NSString * const History = @"History";
static NSString * const HistoryRelated = @"HistoryRelated";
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

static void rememberRelated(NSString *identifier, TLVideoPage *related) {
    if (!identifier || !related) return;
    NSArray *history = library(History);
    NSDictionary *old = [defaults() dictionaryForKey:HistoryRelated];
    NSMutableDictionary *recent = [NSMutableDictionary dictionary];
    for (NSDictionary *video in history) {
        NSString *key = [video objectForKey:@"id"];
        if (!key) continue;
        NSArray *candidates = [old objectForKey:key];
        if ([key isEqualToString:identifier]) {
            NSMutableArray *videos = [NSMutableArray array];
            for (NSDictionary *item in [related items]) {
                if (![[item objectForKey:@"short"] boolValue]) [videos addObject:item];
                if ([videos count] == 6) break;
            }
            candidates = videos;
        }
        if ([candidates count]) [recent setObject:candidates forKey:key];
        if ([recent count] == 3) break;
    }
    [defaults() setObject:recent forKey:HistoryRelated];
}

static UIImage *gridPlaceholder(void) {
    static UIImage *image;
    if (!image) {
        NSString *path = [[NSBundle mainBundle] pathForResource:@"PlaceholderWide" ofType:@"png"];
        if (path) image = [[UIImage alloc] initWithContentsOfFile:path];
    }
    return image;
}

static void alert(NSString *message) {
    UIAlertView *view = [[[UIAlertView alloc] initWithTitle:@"Tubie Lite" message:message delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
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

typedef enum { Library, Browse, Shorts, Search, Local, Settings, Detail, Comments, About, Interval } Page;

static NSString *pageName(Page page) {
    static NSString * const names[] = {@"library", @"browse", @"shorts", @"search",
                                       @"local", @"settings", @"detail", @"comments", @"about", @"interval"};
    return names[page];
}

static NSArray *destinations(void) {
    return [NSArray arrayWithObjects:@"Home", Channels, @"Shorts", @"Search", @"Library", nil];
}

@class TLGridCell;
@interface TLPage : UITableViewController <TLJobDelegate, TLPlayerDelegate, UISearchBarDelegate, UIAlertViewDelegate, UIActionSheetDelegate> {
    Page page;
    NSString *input, *token, *query;
    NSMutableDictionary *video;
    NSArray *items;
    TLVideoPage *currentPage, *firstRelated;
    BOOL playedVideo;
    NSMutableArray *previousPages;
    NSMutableDictionary *images, *loading;
    NSMutableArray *imageOrder;
    TLRefreshHeader *refreshHeader;
    TLJob *request, *playback, *posterJob, *verification;
    UIImage *smallImage;
    TLPlayer *player;
    UIImageView *poster;
    UISearchBar *search;
    UIView *searchTitle, *playerPanel;
    UITableView *infoTable, *relatedTable;
    BOOL changingLayout, legacyPinned;
    BOOL commentsSheet, presentingComments;
    CGFloat commentsWidth;
    BOOL searchIncludesShorts;
    UIButton *play, *audioButton, *replayButton;
    TLStream *prepared, *videoBackup;
    UIView *shade;
    UILabel *failureLabel;
    NSString *failureText;
    BOOL musicOnly, modeOverride, switchPaused, deviceRetried;
    TLVideoRoute route;
    double switchTime;
    UIActivityIndicatorView *spinner, *playSpinner;
    UILabel *message;
    UIButton *retryButton;
    UILabel *titleLabel, *subtitleLabel, *descriptionLabel;
    UIActionSheet *actionSheet;
    BOOL retry, visible, starting, playWhenReady, firstAppearance, unavailable, loadingPage;
    BOOL loop, replay, offerAudio, audioMode, reusedAudio, audioRetried;
    BOOL showingRecent, retried, hiddenPlayback;
}
- (id)initWithPage:(Page)kind title:(NSString *)title value:(NSString *)value;
- (id)initVideo:(NSDictionary *)item thumbnail:(UIImage *)image;
- (BOOL)isVideo;
- (void)resetLoop;
- (void)resetPlayback;
- (TLPlayer *)player;
- (NSString *)videoTitle;
- (NSString *)videoChannel;
- (UIImage *)videoThumbnail;
- (BOOL)canKeepPlayback;
- (BOOL)replaying;
- (BOOL)buffering;
- (void)togglePlayback;
- (void)restartLoop;
@end

@interface TLApp : NSObject <UIApplicationDelegate> {
    UIWindow *window;
    UITabBarController *container;
    TLPage *activePage;
    UIView *nowPlaying;
    BOOL miniVisible;
    UIButton *pauseButton, *closeButton;
    UIControl *returnButton;
    UIActivityIndicatorView *miniSpinner;
    BOOL customFullscreenActive;
    UIImageView *miniThumbnail;
    UILabel *miniTitle, *miniChannel;
    UIViewController *currentPanel;
    CGFloat reservedHeight;
    BOOL backgrounded;
}
- (void)open:(TLPage *)page;
- (void)activatePage:(TLPage *)page;
- (void)endPage:(TLPage *)page;
- (void)showPanel:(UIViewController *)panel;
- (void)hidePanel:(UIViewController *)panel;
- (void)refreshPlayback;
- (BOOL)backgrounded;
- (void)setCustomFullscreenActive:(BOOL)active;
- (void)layoutStatusBar;
- (void)handleRemote:(UIEventSubtype)command;
- (void)returnToVideo;
- (UIView *)playerHost;
@end

static TLApp *app(void) {
    return (TLApp *)[[UIApplication sharedApplication] delegate];
}

static BOOL pad(void) {
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad;
}

static NSUInteger pageLimit(void) {
    return TLVideoPageLimit(pad(), [[UIDevice currentDevice].systemVersion intValue]);
}

static NSUncaughtExceptionHandler *previousExceptionHandler;

static void logUncaughtException(NSException *exception) {
    TLImportantLog(@"Uncaught exception %@ main=%d", TLExceptionSummary(exception), [NSThread isMainThread]);
    if (previousExceptionHandler) previousExceptionHandler(exception);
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
    TLImportantLog(@"launch version=%@ build=%s model=%@ hardware=%@ os=%@ arch=armv%d ramMiB=%llu screen=%dx%d scale=%.1f pad=%d autoAudio=%d",
          version, TL_BUILD_ID, device.model, TLHardwareModel(), device.systemVersion, __ARM_ARCH,
          memory / 1048576, (int)size.width, (int)size.height, scale, pad(), [defaults() boolForKey:@"AutoAudio"]);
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
- (void)layoutSearch;
- (UITableView *)listTable;
- (void)dismissActions;
- (void)performAction:(NSInteger)index;
- (void)openComments;
- (void)clearImages;
- (void)resolve;
- (void)thumbnail:(NSString *)key;
- (NSString *)imageKey:(NSString *)key;
- (void)cancelRequest;
- (void)cancelThumbnails;
- (void)reloadLocal;
- (void)requestList:(TLAction)action value:(NSString *)value;
- (void)loadIfNeeded;
- (void)showStatus:(NSString *)text loading:(BOOL)loadingNow retry:(BOOL)canRetry;
- (void)resetPlayback;
- (void)startPrepared;
- (void)switchMode;
- (void)setFailure:(NSString *)text;
- (void)restorePoster;
- (void)openVideo:(NSDictionary *)item;
- (void)fillGrid:(TLGridCell *)cell path:(NSIndexPath *)path;
- (NSUInteger)videoRowCount;
- (void)updatePlayTitle;
- (void)showRecentSearches;
- (void)start;
- (NSString *)settingKey:(NSString *)item;
@end

@interface TLReturnControl : UIControl {
    CGPoint origin;
}
@end

@implementation TLReturnControl
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    origin = [[touches anyObject] locationInView:self];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    CGPoint end = [[touches anyObject] locationInView:self];
    CGFloat dx = fabsf(end.x-origin.x), dy = origin.y-end.y;
    if ((dy > 24 && dy > dx) || (fabsf(dy) < 12 && dx < 12))
        [self sendActionsForControlEvents:UIControlEventTouchUpInside];
}
@end

@interface TLCommentCell : UITableViewCell {
    UILabel *author, *body;
}
- (void)setComment:(NSDictionary *)comment;
@end

@implementation TLCommentCell
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if ((self = [super initWithStyle:style reuseIdentifier:identifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        author = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        author.font = [UIFont boldSystemFontOfSize:14];
        author.textColor = [UIColor colorWithRed:0.23 green:0.54 blue:0.82 alpha:1];
        [self.contentView addSubview:author];
        body = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        body.numberOfLines = 0;
        body.font = [UIFont systemFontOfSize:15];
        body.lineBreakMode = UILineBreakModeWordWrap;
        [self.contentView addSubview:body];
    }
    return self;
}

- (void)setComment:(NSDictionary *)comment {
    author.text = [comment objectForKey:@"author"];
    body.text = [comment objectForKey:@"text"];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.contentView.bounds.size;
    CGFloat width = MAX(1, size.width-30);
    author.frame = CGRectMake(15, 8, width, 19);
    body.frame = CGRectMake(15, 31, width, MAX(0, size.height-40));
}
@end

@interface TLGridCell : UITableViewCell {
    UIButton *tiles[4];
    UIImageView *thumbs[4];
    UILabel *titles[4], *subtitles[4];
    NSUInteger columns;
}
- (void)setThumbnail:(UIImage *)image column:(NSUInteger)column;
- (BOOL)needsThumbnail:(NSUInteger)column;
- (void)setColumn:(NSUInteger)column count:(NSUInteger)count item:(NSDictionary *)item
            image:(UIImage *)image index:(NSUInteger)index target:(id)target;
@end

@implementation TLGridCell
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if ((self = [super initWithStyle:style reuseIdentifier:identifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        for (NSUInteger i = 0; i < 4; i++) {
            tiles[i] = [UIButton buttonWithType:UIButtonTypeCustom];
            [self.contentView addSubview:tiles[i]];
            thumbs[i] = [[[UIImageView alloc] initWithFrame:CGRectZero] autorelease];
            thumbs[i].contentMode = UIViewContentModeScaleAspectFill;
            thumbs[i].clipsToBounds = YES;
            [tiles[i] addSubview:thumbs[i]];
            titles[i] = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
            titles[i].numberOfLines = 2;
            titles[i].font = [UIFont boldSystemFontOfSize:16];
            titles[i].lineBreakMode = UILineBreakModeTailTruncation;
            [tiles[i] addSubview:titles[i]];
            subtitles[i] = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
            subtitles[i].font = [UIFont systemFontOfSize:14];
            subtitles[i].textColor = [UIColor grayColor];
            [tiles[i] addSubview:subtitles[i]];
        }
    }
    return self;
}

- (void)setColumn:(NSUInteger)column count:(NSUInteger)count item:(NSDictionary *)item
            image:(UIImage *)image index:(NSUInteger)index target:(id)target {
    columns = count;
    UIButton *button = tiles[column];
    button.hidden = !item;
    button.tag = index;
    [button removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside];
    if (item) [button addTarget:target action:@selector(openTile:) forControlEvents:UIControlEventTouchUpInside];
    titles[column].text = [item objectForKey:@"title"];
    subtitles[column].text = TLVideoSubtitle(item);
    button.accessibilityLabel = titles[column].text;
    [self setThumbnail:image column:column];
    [self setNeedsLayout];
}

- (void)setThumbnail:(UIImage *)image column:(NSUInteger)column {
    if (thumbs[column].image != image) thumbs[column].image = image;
}

- (BOOL)needsThumbnail:(NSUInteger)column {
    return !thumbs[column].image || thumbs[column].image == gridPlaceholder();
}

- (void)clearThumbnails {
    for (NSUInteger i = 0; i < 4; i++) thumbs[i].image = nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!columns) return;
    CGFloat width = floor(self.contentView.bounds.size.width/columns);
    CGFloat height = MAX(0, self.contentView.bounds.size.height-82);
    for (NSUInteger i = 0; i < columns; i++) {
        tiles[i].frame = CGRectMake(i*width, 0, width, height+82);
        thumbs[i].frame = CGRectMake(10, 8, width-20, height);
        titles[i].frame = CGRectMake(10, height+12, width-20, 40);
        subtitles[i].frame = CGRectMake(10, height+52, width-20, 22);
    }
}
@end

@implementation TLPage
- (id)initWithPage:(Page)kind title:(NSString *)title value:(NSString *)value {
    BOOL grouped = kind == Settings || kind == About || kind == Library || kind == Interval;
    if ((self = [super initWithStyle:grouped ? UITableViewStyleGrouped : UITableViewStylePlain])) {
        page = kind;
        musicOnly = [defaults() boolForKey:@"MusicOnly"];
        self.title = title;
        input = [value copy];
        images = [[NSMutableDictionary alloc] init];
        loading = [[NSMutableDictionary alloc] init];
        imageOrder = [[NSMutableArray alloc] init];
        previousPages = [[NSMutableArray alloc] init];
    }
    return self;
}

- (id)initVideo:(NSDictionary *)item thumbnail:(UIImage *)image {
    if ((self = [self initWithPage:Detail title:@"Video" value:[item objectForKey:@"id"]])) {
        self.hidesBottomBarWhenPushed = YES;
        smallImage = [image retain];
        video = [item mutableCopy];
        route.kind = TLVideoType(video);
        firstAppearance = YES;
        audioMode = [defaults() boolForKey:@"AudioOnly"];
    }
    return self;
}

- (void)dealloc {
    search.delegate = nil;
    [input release];
    [query release];
    [token release];
    [video release];
    [smallImage release];
    [posterJob cancel];
    [posterJob release];
    [verification cancel];
    [verification release];
    [videoBackup release];
    [failureText release];
    [items release];
    [currentPage release];
    [firstRelated release];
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
    [self dismissActions];
    [super dealloc];
}

- (UITableView *)listTable {
    return relatedTable ?: infoTable ?: self.tableView;
}

- (void)setItems:(NSArray *)list {
    [list retain];
    [items release];
    items = list;
    if ([self isViewLoaded]) {
        UITableView *table = [self listTable];
        if (page == Browse || page == Search || page == Shorts || page == Local)
            table.separatorStyle = [items count] ? UITableViewCellSeparatorStyleSingleLine : UITableViewCellSeparatorStyleNone;
        [table reloadData];
    }
}

- (void)cancelRequest {
    [verification cancel];
    [verification release];
    verification = nil;
    [request cancel];
    [request release];
    request = nil;
    loadingPage = NO;
    if (refreshHeader.refreshing) [refreshHeader finish:self.tableView];
    [self showStatus:nil loading:NO retry:NO];
}

- (void)resetPages {
    [previousPages removeAllObjects];
    [currentPage release];
    currentPage = nil;
}

- (void)showPage:(TLVideoPage *)batch forward:(BOOL)forward {
    [batch withPageSize:pageLimit()];
    BOOL changingPage = currentPage != nil;
    if (forward && currentPage) {
        [previousPages addObject:currentPage];
        if ([previousPages count] > 3) [previousPages removeObjectAtIndex:0];
    }
    [batch retain];
    [currentPage release];
    currentPage = batch;
    if (changingPage) [self cancelThumbnails];
    [verification cancel];
    [verification release];
    verification = nil;
    if (musicOnly && [[batch items] count]) {
        [self setItems:[NSArray array]];
        verification = [[TLJob verify:[batch items] delegate:self] retain];
        if (page != Detail) [self showStatus:@"Checking music categories\u2026" loading:YES retry:NO];
    } else [self setItems:[batch items]];

    if (changingPage && page == Detail && [[self listTable] numberOfRowsInSection:1]) {
        [[self listTable] scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]
                              atScrollPosition:UITableViewScrollPositionTop animated:NO];
    } else if (page != Detail) [[self listTable] setContentOffset:CGPointZero animated:NO];
}

- (void)loadNextPage {
    if (request || verification || ![currentPage hasNext]) return;
    TLVideoPage *local = [currentPage nextLocalPage];
    if (local) {
        [self showPage:local forward:YES];
        return;
    }
    NSMutableSet *excluded = [NSMutableSet set];
    for (TLVideoPage *batch in previousPages)
        for (NSDictionary *item in [batch items]) [excluded addObject:[item objectForKey:@"id"]];
    for (NSDictionary *item in [currentPage items]) [excluded addObject:[item objectForKey:@"id"]];
    TLAction action = page == Detail ? TLRelated : page == Search ? TLSearch : page == Shorts ? TLShorts : TLFeed;
    if ([currentPage continueWithTopicSearch]) action = TLTopicSearch;
    loadingPage = YES;
    if (currentPage.homeMix) request = [[TLJob home:currentPage.homeMix delegate:self] retain];
    else request = [[TLJob nextPage:action input:input continuation:currentPage.continuation
                          excluding:excluded delegate:self] retain];
    [[self listTable] reloadData];
}

- (void)previousPage {
    if (![previousPages count]) return;
    [self cancelRequest];
    TLVideoPage *batch = [[[previousPages lastObject] retain] autorelease];
    [previousPages removeLastObject];
    [self showPage:batch forward:NO];
}

- (NSUInteger)columns {
    if (!pad() || page == Detail || page == Comments || [input isEqualToString:Channels] ||
        ![[items lastObject] isKindOfClass:[NSDictionary class]]) return 1;
    return UIInterfaceOrientationIsLandscape(self.interfaceOrientation) ? 4 : 3;
}

- (NSUInteger)videoRowCount {
    return TLGridRows([items count], [self columns]);
}

- (BOOL)isPrevious:(NSIndexPath *)path {
    return [previousPages count] && path.row == 0 && (page != Detail || path.section == 1);
}

- (BOOL)isMore:(NSIndexPath *)path {
    return [currentPage hasNext] && (page != Detail || path.section == 1) &&
           path.row == (NSInteger)[self videoRowCount] + ([previousPages count] ? 1 : 0);
}

- (id)itemAtPath:(NSIndexPath *)path {
    NSInteger row = (path.row - ([previousPages count] ? 1 : 0)) * (NSInteger)[self columns];
    if (row < 0 || (NSUInteger)row >= [items count]) return nil;
    return [items objectAtIndex:row];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (refreshHeader && !request && !verification && (page != Search || [query length]))
        [refreshHeader track:scrollView];
    if (legacyPinned && playerPanel.superview == scrollView) {
        CGRect panelFrame = playerPanel.frame;
        panelFrame.origin.y = scrollView.contentOffset.y;
        playerPanel.frame = panelFrame;
        [scrollView bringSubviewToFront:playerPanel];
    }
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!refreshHeader || request || verification || !visible || (page == Search && ![query length])) return;
    if (![refreshHeader begin:scrollView]) return;
    if (page == Local) {
        [self cancelThumbnails];
        [refreshHeader finish:scrollView];
        [self reloadLocal];
        return;
    }
    if (page == Search) [self requestList:TLSearch value:query];
    else if (page == Shorts) [self requestList:TLShorts value:@"#shorts"];
    else [self requestList:TLFeed value:input];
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
    if (loadingNow && request.action == TLSuggest) y = bounds.origin.y + bounds.size.height/3;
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
        refreshHeader.hidden = NO;
        searchIncludesShorts = [defaults() boolForKey:@"ShowShortsInSearch"];
        [self clearImages];
        [self setItems:nil];
    }
    [self requestList:action value:value];
    [self showStatus:@"Loading\u2026" loading:YES retry:NO];
}

- (void)requestList:(TLAction)action value:(NSString *)value {
    if (action == TLFeed && [value isEqualToString:@"FEwhat_to_watch"]) {
        NSArray *suggestions = TLRecommendations(library(History), [defaults() dictionaryForKey:HistoryRelated]);
        TLHomeMix *mix = [[[TLHomeMix alloc] initWithLimit:pageLimit() suggestions:suggestions] autorelease];
        request = [[TLJob home:mix delegate:self] retain];
    } else request = [[TLJob start:action input:value delegate:self] retain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = 72;
    if (page == Browse || page == Search || page == Shorts || page == Local) {
        self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
        self.tableView.alwaysBounceVertical = YES;
        CGRect frame = CGRectMake(0, -60, self.tableView.bounds.size.width, 60);
        refreshHeader = [[[TLRefreshHeader alloc] initWithFrame:frame] autorelease];
        [self.tableView addSubview:refreshHeader];
        refreshHeader.hidden = page == Search && ![query length];
    }
    if (page == Library) {
        self.tableView.rowHeight = 44;
        [self setItems:[NSArray arrayWithObjects:History, Later, @"Settings", nil]];
    } else if (page == Settings) {
        self.tableView.rowHeight = 44;
        NSMutableArray *rows = [NSMutableArray arrayWithObject:@"Start Automatically"];
        if ([MPMoviePlayerController instancesRespondToSelector:@selector(view)]) {
            [rows addObject:@"Start in Fullscreen"];
            [rows addObject:@"Fullscreen Player"];
        }
        if (TLBackgroundSupported()) [rows addObject:@"Background Playback"];
        [rows addObjectsFromArray:[NSArray arrayWithObjects:@"Show Shorts in Search", @"Skip Interval",
                                  @"Diagnostic Log", @"Advanced", @"About", nil]];
        [self setItems:rows];
    } else if (page == Interval) {
        self.tableView.rowHeight = 44;
        [self setItems:[NSArray arrayWithObjects:@"3 seconds", @"5 seconds", @"10 seconds", @"15 seconds", @"30 seconds", @"60 seconds", nil]];
    } else if (page == About) {
        self.tableView.rowHeight = 44;
        NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        NSString *revision = [NSString stringWithUTF8String:TL_BUILD_ID];
        if (![revision length]) revision = @"local";
        if ([revision length] > 7) revision = [revision substringToIndex:7];
        [self setItems:[NSArray arrayWithObjects:
            [NSArray arrayWithObjects:@"Version", [NSString stringWithFormat:@"%@ (%@)", version, revision], nil],
            [NSArray arrayWithObjects:@"Author", @"Samcejko", nil],
            [NSArray arrayWithObjects:@"Maintainer", @"minhtridotnet", nil],
            [NSArray arrayWithObjects:@"Root Certificates", [NSString stringWithFormat:@"%lu", (unsigned long)[TLHTTP rootCertificateCount]], nil],
            [NSArray arrayWithObjects:@"Device", [NSString stringWithFormat:@"%@ - %@", TLHardwareModel(),
                                   TLSystemName([UIDevice currentDevice].systemVersion)], nil], nil]];
    } else if (page == Search) {
        searchTitle = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        search = [[[UISearchBar alloc] initWithFrame:CGRectZero] autorelease];
        [searchTitle addSubview:search];
        search.text = query;
        search.delegate = self;
        search.placeholder = @"Search YouTube";
        self.navigationItem.titleView = searchTitle;
        [self layoutSearch];
        if (![query length]) [self showRecentSearches];
    } else if (page == Detail) {
        [self buildDetail];
    } else if (page == Browse && [input isEqualToString:@"FEwhat_to_watch"]) {
        [self buildTopics];
    }
}

- (void)buildTopics {
    NSArray *names = TLTopicNames();
    self.navigationItem.title = @"Tubie Lite";
    UIScrollView *bar = [[[UIScrollView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 44)] autorelease];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    bar.showsHorizontalScrollIndicator = NO;
    bar.backgroundColor = [UIColor colorWithWhite:0.94 alpha:1];
    CGFloat x = 6;
    for (NSUInteger i = 0; i < [names count]; i++) {
        NSString *title = [names objectAtIndex:i];
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.tag = i;
        button.titleLabel.font = [UIFont boldSystemFontOfSize:16];
        CGFloat width = ceil([title sizeWithFont:button.titleLabel.font].width) + 26;
        button.frame = CGRectMake(x, 0, width, 44);
        [button setTitle:title forState:UIControlStateNormal];
        [button setTitleColor:i == 0 ? [UIColor blueColor] : [UIColor darkGrayColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor grayColor] forState:UIControlStateHighlighted];
        [button addTarget:self action:@selector(openTopic:) forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:button];
        x += width;
    }
    bar.contentSize = CGSizeMake(x+6, 44);
    self.tableView.tableHeaderView = bar;
}

- (void)openTopic:(UIButton *)sender {
    NSString *topic = [TLTopicIDs() objectAtIndex:sender.tag];
    if ([topic isEqualToString:input]) return;
    NSString *title = [TLTopicNames() objectAtIndex:sender.tag];
    [app() open:[[[TLPage alloc] initWithPage:Browse title:title value:topic] autorelease]];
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

- (void)minimizePlayback {
    if (!visible || ![self canKeepPlayback] || (!starting && !playWhenReady) ||
        self.navigationController.topViewController != self) return;
    [UIView beginAnimations:nil context:nil];
    [UIView setAnimationDuration:0.25];
    playerPanel.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height);
    [UIView commitAnimations];
    [self.navigationController popViewControllerAnimated:YES];
}

- (BOOL)allowFullscreen {
    return visible && !hiddenPlayback;
}

- (void)setCustomFullscreenActive:(BOOL)active {
    [app() setCustomFullscreenActive:active];
}

- (BOOL)canKeepPlayback {
    return audioMode || [MPMoviePlayerController instancesRespondToSelector:@selector(view)];
}

- (BOOL)loopEnabled {
    return loop;
}

- (BOOL)isShort {
    return [[video objectForKey:@"short"] boolValue];
}

- (BOOL)replaying {
    return replay;
}

- (BOOL)buffering {
    return playWhenReady || [player buffering] || (loop && replay);
}

- (void)togglePlayback {
    if (replay && ![app() backgrounded]) [self start];
    else [player togglePlay];
}

- (NSString *)videoTitle {
    return [video objectForKey:@"title"] ?: input;
}

- (NSString *)videoChannel {
    return [video objectForKey:@"author"];
}

- (UIImage *)videoThumbnail {
    return smallImage ?: placeholder();
}

- (UIImage *)videoArtwork {
    return poster.image ?: [self videoThumbnail];
}

- (void)resetLoop {
    loop = NO;
    if (!starting) [player discardCache];
}

- (void)reloadLocal {
    [self showStatus:nil loading:NO retry:NO];
    [self resetPages];
    if ([input isEqualToString:Channels]) [self setItems:library(input)];
    else [self showPage:[[[TLVideoPage alloc] initWithVideos:library(input) offset:0 continuation:nil] autorelease] forward:NO];
    if (![library(input) count]) [self showStatus:@"Nothing here" loading:NO retry:NO];
    if ([input isEqualToString:History]) {
        self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:
            UIBarButtonSystemItemTrash target:self action:@selector(clearHistory)] autorelease];
        self.navigationItem.rightBarButtonItem.enabled = [library(History) count] > 0;
    }
    [self.tableView setContentOffset:CGPointZero animated:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (presentingComments) {
        presentingComments = NO;
        return;
    }
    visible = YES;
    if (!commentsSheet) [app() showPanel:self];
    if (search) [self layoutSearch];
    TLLog(@"screen appear page=%@", pageName(page));
    BOOL filter = [defaults() boolForKey:@"MusicOnly"];
    if (filter != musicOnly && (page == Browse || page == Search || page == Shorts || page == Detail)) {
        [self cancelRequest];
        [self resetPages];
        [self clearImages];
        [self setItems:nil];
    }
    musicOnly = filter;
    if (page == Local) [self reloadLocal];
    else if (page == Settings || page == Library) [[self listTable] reloadData];
    else if (page == Search && ![search.text length]) [self showRecentSearches];
    else if (page == Search && [query length] && searchIncludesShorts != [defaults() boolForKey:@"ShowShortsInSearch"])
        [self load:TLSearch value:query];
    else if (page == Detail) {
        playerPanel.transform = CGAffineTransformIdentity;
        if (!modeOverride && !starting && !replay && !unavailable && audioMode != [defaults() boolForKey:@"AudioOnly"]) {
            audioMode = [defaults() boolForKey:@"AudioOnly"];
            [prepared release];
            prepared = nil;
        }
        [self layoutDetail];
        if (hiddenPlayback) {
            hiddenPlayback = NO;
            if (replay && !loop) [app() endPage:self];
            [[self listTable] setContentOffset:CGPointZero animated:NO];
        }
        if (!starting && !audioMode && prepared && ![prepared.videoSettings isEqual:TLVideoSettings()]) {
            [prepared release];
            prepared = nil;
        }
        if (!playback && !prepared && !starting && !unavailable && !replay) [self resolve];
    }
    [self loadIfNeeded];
    if (items && page != Local) [[self listTable] reloadData];
    if (page == Detail && !poster.image) poster.image = smallImage ?: placeholder();
    if (page == Detail && !posterJob && poster.image.size.width < (pad() ? 640 : 320)) {
        posterJob = [[TLJob start:pad() ? TLPadPoster : TLPhonePoster input:input delegate:self] retain];
        if (!smallImage) [self thumbnail:input];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!commentsSheet) [app() showPanel:self];
    if (search) [self layoutSearch];
    [app() layoutStatusBar];
    if (page == Comments && commentsWidth != self.tableView.bounds.size.width) [self.tableView reloadData];
    if (page == Detail) {
        [self layoutDetail];
        if (starting) [player returnToInline];
    }
    if (!firstAppearance) {
        if (page == Detail && !starting && !playback && !playWhenReady) [self restorePoster];
        return;
    }
    firstAppearance = NO;
    if (!starting && !unavailable && [defaults() boolForKey:@"Autoplay"]) [self start];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (page == Detail && presentingComments) return;
    if ([player usingSystemFullscreen] && self.navigationController.topViewController == self &&
        (!self.tabBarController || self.tabBarController.selectedViewController == self.navigationController)) return;
    visible = NO;
    [app() hidePanel:self];
    TLLog(@"screen leave page=%@", pageName(page));
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    BOOL interrupted = verification != nil;
    [self cancelRequest];
    if (!currentPage && page == Browse && [input isEqualToString:@"FEwhat_to_watch"]) [self setItems:nil];
    if (interrupted && currentPage) {
        [self resetPages];
        [self setItems:nil];
    }
    [search resignFirstResponder];
    [self dismissActions];
    if (page == Detail && (starting || playWhenReady || (replay && loop)) && [self canKeepPlayback]) {
        hiddenPlayback = YES;
        if (loop && replay) [self performSelector:@selector(restartLoop) withObject:nil afterDelay:0.4];
        [player collapse];
        [player leaveInline];
    } else if (page == Detail) [self resetPlayback];
    [self cancelThumbnails];
    if (!hiddenPlayback) {
        [posterJob cancel];
        [posterJob release];
        posterJob = nil;
    }
}

- (void)viewDidUnload {
    refreshHeader = nil;
    [super viewDidUnload];
    [app() hidePanel:self];
    [self resetPlayback];
    [player release];
    player = nil;
    poster = nil;
    playerPanel = nil;
    legacyPinned = NO;
    infoTable = relatedTable = nil;
    shade = nil;
    failureLabel = nil;
    play = audioButton = replayButton = nil;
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
        searchTitle = nil;
    }
}

- (void)cancelThumbnails {
    for (TLJob *job in [loading allValues]) [job cancel];
    [loading removeAllObjects];
}

- (void)clearImages {
    [self cancelThumbnails];
    [images removeAllObjects];
    [imageOrder removeAllObjects];
    if ([self isViewLoaded]) {
        for (UITableViewCell *cell in [[self listTable] visibleCells]) {
            if ([cell isKindOfClass:[TLGridCell class]]) [(TLGridCell *)cell clearThumbnails];
            else cell.imageView.image = nil;
        }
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
        if ([self isViewLoaded]) [[self listTable] reloadData];
    }
    if (!starting && !hiddenPlayback) [super didReceiveMemoryWarning];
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

- (void)layoutSearch {
    UINavigationBar *bar = self.navigationController.navigationBar;
    CGFloat width = bar.bounds.size.width;
    CGFloat height = bar.bounds.size.height;
    if (!width || !height) return;
    BOOL compact = !pad() && height <= 32;
    CGFloat box = compact ? 32 : 44;
    searchTitle.bounds = CGRectMake(0, 0, width-16, box);
    UIView *parent = searchTitle.superview;
    if (parent) searchTitle.center = [bar convertPoint:CGPointMake(width/2, height/2) toView:parent];
    search.frame = CGRectMake(0, compact ? -1 : 0, width-16, box);
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)bar {
    UITextField *field = searchFieldInView(bar);
    field.enablesReturnKeyAutomatically = NO;
}

- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [query release];
    query = nil;
    refreshHeader.hidden = YES;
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
    playerPanel = [[[UIView alloc] initWithFrame:player.frame] autorelease];
    playerPanel.backgroundColor = [UIColor blackColor];
    [playerPanel addSubview:player];
    poster = [[[UIImageView alloc] initWithFrame:player.frame] autorelease];
    poster.contentMode = [self isShort] ? UIViewContentModeScaleAspectFit : UIViewContentModeScaleAspectFill;
    poster.clipsToBounds = YES;
    poster.image = smallImage ?: placeholder();
    [playerPanel addSubview:poster];
    shade = [[[UIView alloc] initWithFrame:poster.frame] autorelease];
    shade.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    shade.userInteractionEnabled = NO;
    [playerPanel addSubview:shade];
    failureLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    failureLabel.textAlignment = UITextAlignmentCenter;
    failureLabel.backgroundColor = [UIColor clearColor];
    failureLabel.textColor = [UIColor whiteColor];
    failureLabel.font = [UIFont boldSystemFontOfSize:16];
    failureLabel.numberOfLines = 2;
    [shade addSubview:failureLabel];
    play = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    play.frame = CGRectMake(75, 68, 170, 44);
    play.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                             UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [play addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    [playerPanel addSubview:play];
    replayButton = [UIButton buttonWithType:UIButtonTypeCustom];
    replayButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    replayButton.accessibilityLabel = @"Replay";
    [replayButton setImage:TLPlaybackIcon(TLReplayIcon) forState:UIControlStateNormal];
    [replayButton addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    [playerPanel addSubview:replayButton];
    audioButton = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    [audioButton setTitle:@"Audio Only" forState:UIControlStateNormal];
    [audioButton addTarget:self action:@selector(startAudio) forControlEvents:UIControlEventTouchUpInside];
    [playerPanel addSubview:audioButton];
    play.hidden = !prepared && !unavailable && !replay;
    [play setTitle:@"Play" forState:UIControlStateNormal];
    playSpinner = [[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge] autorelease];
    playSpinner.backgroundColor = [UIColor clearColor];
    playSpinner.opaque = NO;
    [playerPanel addSubview:playSpinner];
    if (!prepared && !unavailable && !replay) [playSpinner startAnimating];
    titleLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    titleLabel.numberOfLines = 0;
    titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [header addSubview:titleLabel];
    subtitleLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    subtitleLabel.numberOfLines = 0;
    subtitleLabel.font = [UIFont systemFontOfSize:14];
    subtitleLabel.textColor = [UIColor grayColor];
    [header addSubview:subtitleLabel];
    descriptionLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    descriptionLabel.font = [UIFont systemFontOfSize:14];
    descriptionLabel.numberOfLines = 0;
    [header addSubview:descriptionLabel];
    self.tableView.tableHeaderView = header;
    // Keep the iPad movie in its original window while the header moves between tables.
    if (pad()) [self.tableView addSubview:playerPanel];
    else [header addSubview:playerPanel];
    self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Actions"
        style:UIBarButtonItemStyleBordered target:self action:@selector(actions)] autorelease];
    [self updatePlayTitle];
}

- (void)updateDetailLayout:(CGSize)size {
    BOOL landscape = size.width > size.height;
    BOOL fixed = pad() || !landscape;
    BOOL split = pad() && landscape;
    // The legacy phone keeps a single table. Its header reserves the player area
    // while the panel itself stays at the top of the visible scroll bounds.
    if (![MPMoviePlayerController instancesRespondToSelector:@selector(view)]) {
        if (legacyPinned != fixed) {
            legacyPinned = fixed;
            UIView *host = fixed ? (UIView *)self.tableView : self.tableView.tableHeaderView;
            [host addSubview:playerPanel];
        }
        return;
    }
    if (fixed == (infoTable != nil) && split == (relatedTable != nil)) return;
    UITableView *outer = self.tableView;
    UITableView *previous = [self listTable];
    UIView *header = [[(infoTable ?: outer).tableHeaderView retain] autorelease];
    UIView *panel = pad() ? nil : [[playerPanel retain] autorelease];
    CGFloat scroll = (infoTable ?: outer).contentOffset.y;
    NSIndexPath *first = nil;
    for (NSIndexPath *path in [previous indexPathsForVisibleRows]) {
        if (path.section == 1 && ![self isPrevious:path] && ![self isMore:path]) {
            first = path;
            break;
        }
    }
    NSInteger index = first ? first.row - ([previousPages count] ? 1 : 0) : -1;
    if (pad() && infoTable) {
        infoTable.tableHeaderView = nil;
        [infoTable removeFromSuperview];
        [relatedTable removeFromSuperview];
        infoTable = relatedTable = nil;
    }
    if (fixed) {
        outer.tableHeaderView = nil;
        outer.scrollEnabled = NO;
        outer.separatorStyle = UITableViewCellSeparatorStyleNone;
        if (panel) [outer addSubview:panel];
        infoTable = [[[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain] autorelease];
        infoTable.rowHeight = 72;
        if (split) {
            relatedTable = [[[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain] autorelease];
            relatedTable.rowHeight = 84;
        }
        for (UITableView *table in [NSArray arrayWithObjects:infoTable, relatedTable, nil]) {
            table.delegate = self;
            table.dataSource = self;
            [outer addSubview:table];
        }
        infoTable.tableHeaderView = header;
        [outer setContentOffset:CGPointZero animated:NO];
    } else {
        infoTable.tableHeaderView = nil;
        [relatedTable removeFromSuperview];
        [infoTable removeFromSuperview];
        relatedTable = infoTable = nil;
        if (panel) [header addSubview:panel];
        outer.tableHeaderView = header;
        outer.scrollEnabled = YES;
        outer.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    }
    [outer reloadData];
    if (fixed) [[self listTable] reloadData];
    if (index >= 0 && (NSUInteger)index < [items count]) {
        NSInteger row = index + ([previousPages count] ? 1 : 0);
        [[self listTable] scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:1]
                               atScrollPosition:UITableViewScrollPositionTop animated:NO];
    } else {
        [(infoTable ?: outer) setContentOffset:CGPointMake(0, MAX(0, scroll)) animated:NO];
    }
}

- (void)layoutDetail {
    CGSize size = self.tableView.bounds.size;
    if (!playerPanel || size.width <= 0 || size.height <= 0 || changingLayout) return;
    changingLayout = YES;
    [self updateDetailLayout:size];
    UITableView *details = infoTable ?: self.tableView;
    UIView *header = details.tableHeaderView;
    CGFloat width = size.width - (relatedTable ? 320 : 0);
    CGFloat height = MIN(width * 9/16, size.height);
    if (relatedTable) relatedTable.frame = CGRectMake(width, 0, 320, size.height);
    if (infoTable) infoTable.frame = CGRectMake(0, height, width, size.height-height);
    playerPanel.frame = CGRectMake(0, legacyPinned ? self.tableView.contentOffset.y : 0, width, height);
    [player refreshInlineFrame:CGRectMake(0, 0, width, height)];
    poster.frame = CGRectMake(0, 0, width, height);
    shade.frame = poster.frame;
    shade.hidden = !unavailable || play.hidden;
    failureLabel.text = failureText;
    failureLabel.frame = CGRectMake(10, height/2-70, width-20, 44);
    replayButton.hidden = !replay || play.hidden;
    replayButton.frame = CGRectMake(width/2-24, height/2-24, 48, 48);
    audioButton.hidden = !offerAudio || play.hidden;
    CGFloat middle = width/2, y = height/2-(shade.hidden ? 22 : 12);
    play.frame = replay ? CGRectZero : audioButton.hidden ? CGRectMake(middle-85, y, 170, 44) :
        CGRectMake(middle-123, y, 104, 44);
    audioButton.frame = CGRectMake(middle-9, y, 132, 44);
    playSpinner.center = CGPointMake(middle, height/2);
    titleLabel.text = [video objectForKey:@"title"] ?: input;
    NSMutableArray *parts = [NSMutableArray array];
    NSString *subtitle = [video objectForKey:@"author"];
    if ([subtitle length]) [parts addObject:subtitle];
    for (NSString *key in [NSArray arrayWithObjects:@"date", @"likes", nil]) {
        NSString *value = [video objectForKey:key];
        if ([value length]) [parts addObject:value];
    }
    subtitleLabel.text = [parts componentsJoinedByString:@" \u00b7 "];
    if (infoTable) height = 0;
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
    details.tableHeaderView = header;
    if (pad() || legacyPinned) [self.tableView bringSubviewToFront:playerPanel];
    changingLayout = NO;
}

- (void)willRotateToInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration {
    [super willRotateToInterfaceOrientation:orientation duration:duration];
    if (page == Detail && pad()) [player willRotate];
}

- (void)willAnimateRotationToInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration {
    [super willAnimateRotationToInterfaceOrientation:orientation duration:duration];
    if (search) [self layoutSearch];
    if (page == Detail) [self layoutDetail];
    [app() layoutStatusBar];
}

- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)old {
    if (search) [self layoutSearch];
    [app() layoutStatusBar];
    if (page == Detail) {
        [self layoutDetail];
        if (pad()) [player didRotate];
    }
    [app() refreshPlayback];
    if (page == Comments || page == Settings || page == About || page == Library || page == Interval || pad()) [[self listTable] reloadData];
    if (message && !message.hidden) [self showStatus:message.text loading:[spinner isAnimating] retry:!retryButton.hidden];
}

- (BOOL)containsItemIn:(NSString *)key field:(NSString *)field {
    NSString *value = [video objectForKey:field];
    if (![value length]) return NO;
    for (NSDictionary *item in library(key))
        if ([[item objectForKey:field] isEqual:value]) return YES;
    return NO;
}

- (void)openComments {
    TLPage *comments = [[[TLPage alloc] initWithPage:Comments title:@"Comments" value:token] autorelease];
    if (!pad()) {
        [app() open:comments];
        return;
    }
    presentingComments = YES;
    comments->commentsSheet = YES;
    comments.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closeComments)] autorelease];
    UINavigationController *sheet = [[[UINavigationController alloc] initWithRootViewController:comments] autorelease];
    sheet.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentModalViewController:sheet animated:YES];
}

- (void)closeComments {
    [self dismissModalViewControllerAnimated:YES];
    presentingComments = NO;
}

- (void)actions {
    if (actionSheet) {
        [self dismissActions];
        return;
    }
    NSMutableArray *titles = [NSMutableArray arrayWithObjects:@"Watch Later", @"Subscribe", @"Stats for Nerds", @"Loop", nil];
    NSMutableIndexSet *selected = [NSMutableIndexSet indexSet];
    if ([self containsItemIn:Later field:@"id"]) [selected addIndex:0];
    if ([self containsItemIn:Channels field:@"channel"]) [selected addIndex:1];
    if ([player statsVisible]) [selected addIndex:2];
    if (loop) [selected addIndex:3];
    if ([MPMoviePlayerController instancesRespondToSelector:@selector(view)])
        [titles addObject:audioMode ? @"Switch to Video" : @"Switch to Audio Only"];
    for (NSUInteger i = 0; i < [titles count]; i++) {
        if ([selected containsIndex:i]) {
            NSString *title = [[titles objectAtIndex:i] stringByAppendingString:@" \u2713"];
            [titles replaceObjectAtIndex:i withObject:title];
        }
    }
    actionSheet = [[UIActionSheet alloc] initWithTitle:pad() ? @"Playback settings" : nil
        delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    for (NSString *title in titles) [actionSheet addButtonWithTitle:title];
    actionSheet.cancelButtonIndex = [actionSheet addButtonWithTitle:@"Cancel"];
    if (pad()) [actionSheet showFromBarButtonItem:self.navigationItem.rightBarButtonItem animated:YES];
    else [actionSheet showInView:self.navigationController.view];
}

- (void)dismissActions {
    actionSheet.delegate = nil;
    [actionSheet dismissWithClickedButtonIndex:actionSheet.cancelButtonIndex animated:NO];
    [actionSheet release];
    actionSheet = nil;
}

- (void)actionSheet:(UIActionSheet *)sheet didDismissWithButtonIndex:(NSInteger)index {
    if (sheet != actionSheet) return;
    actionSheet = nil;
    [sheet autorelease];
    if (index != sheet.cancelButtonIndex) [self performAction:index];
}

- (void)performAction:(NSInteger)index {
    if (index == 0) save(Later, video, YES);
    else if (index == 1) {
        if ([[video objectForKey:@"channel"] length]) save(Channels, video, YES);
        else alert(@"Channel information is unavailable.");
    } else if (index == 2) [player showStats];
    else if (index == 3) loop = !loop;
    else if (index == 4 && [MPMoviePlayerController instancesRespondToSelector:@selector(view)]) [self switchMode];
}

- (void)updatePlayTitle {
    NSString *title = @"Play";
    if (unavailable) title = @"Retry";
    [play setTitle:title forState:UIControlStateNormal];
    if (page == Detail && [self isViewLoaded]) [self layoutDetail];
}

- (void)resetPlayback {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(restartLoop) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(restorePoster) object:nil];
    [app() endPage:self];
    hiddenPlayback = NO;
    [playback cancel];
    [playback release];
    playback = nil;
    [player stop];
    [player discardCache];
    switchTime = 0;
    switchPaused = NO;
    starting = NO;
    playWhenReady = NO;
    if (!prepared) retry = retried = NO;
    [playSpinner stopAnimating];
    poster.hidden = NO;
    play.hidden = NO;
    [self updatePlayTitle];
}

- (void)start {
    if (starting) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(restartLoop) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(restorePoster) object:nil];
    [app() activatePage:self];
    replayButton.hidden = YES;
    if (!replay && !modeOverride && !unavailable) audioMode = [defaults() boolForKey:@"AudioOnly"];
    deviceRetried = NO;
    replay = NO;
    retry = retried = NO;
    if (unavailable) {
        audioRetried = reusedAudio = NO;
        [prepared release];
        prepared = nil;
    }
    offerAudio = NO;
    if (!audioMode && prepared && (prepared.requestedHeight != TLResolution() || prepared.tier != TLQualityTier() ||
                                   ![prepared.videoSettings isEqual:TLVideoSettings()])) {
        [prepared release];
        prepared = nil;
    }
    if (!prepared || (prepared.expires <= [NSDate timeIntervalSinceReferenceDate] + 10 && ![player cachedAudio])) {
        playWhenReady = YES;
        [self resolve];
    } else [self startPrepared];
}

- (void)resolve {
    if (playback) return;
    unavailable = NO;
    audioButton.hidden = YES;
    if (!retry && !deviceRetried) route.repairTried = route.repairFirst = NO;
    BOOL live = route.kind == TLVideoLive;
    shade.hidden = YES;
    if (audioMode) playback = [[TLJob audio:input live:live fallback:(audioRetried ? nil : videoBackup)
        hlsOnly:prepared.directAudio delegate:self] retain];
    else playback = [[TLJob play:input route:route retry:retry candidates:retry ? prepared.alternatives : nil delegate:self] retain];
    [prepared release];
    prepared = nil;
    play.hidden = replayButton.hidden = YES;
    [playSpinner startAnimating];
    [app() refreshPlayback];
}

- (void)startPrepared {
    starting = YES;
    unavailable = offerAudio = NO;
    audioButton.hidden = YES;
    playWhenReady = NO;
    play.hidden = replayButton.hidden = YES;
    poster.hidden = YES;
    [playSpinner startAnimating];
    retry = prepared.variant != nil;
    shade.hidden = YES;
    BOOL started = audioMode ? [player startAudio:prepared video:input image:poster.image position:switchTime paused:switchPaused delegate:self] :
                               [player start:prepared video:input position:switchTime paused:switchPaused delegate:self];
    switchTime = 0;
    switchPaused = NO;
    if (started && ![player playing]) [playSpinner stopAnimating];
    if (started && hiddenPlayback) [player leaveInline];
    if (started) [player publishPlayback];
    [app() refreshPlayback];
    if (!started) [self playbackEnded:audioMode ? TLAudioError : TLNetworkError];
}

- (void)playbackStateChanged {
    [player publishPlayback];
    [app() refreshPlayback];
}

- (void)refreshPausedMovieAt:(double)seconds {
    [player stop];
    starting = retry = retried = deviceRetried = NO;
    switchTime = seconds;
    switchPaused = playWhenReady = YES;
    [self resolve];
}

- (void)playbackReady {
    [playSpinner stopAnimating];
    save(History, video, NO);
    playedVideo = YES;
    rememberRelated(input, firstRelated);
    [app() refreshPlayback];
}

- (void)restartLoop {
    if (loop && replay && (visible || hiddenPlayback) && ![app() backgrounded]) [self start];
}

- (void)switchMode {
    BOOL resume = starting || playWhenReady;
    BOOL wasFailed = unavailable;
    switchTime = starting ? [player playbackPosition] : 0;
    switchPaused = starting && ![player playing];
    [player stop];
    [player discardCache];
    [playback cancel];
    [playback release];
    playback = nil;
    starting = replay = unavailable = offerAudio = retry = retried = NO;
    modeOverride = YES;
    audioMode = !audioMode;
    if (audioMode && prepared.videoList && (!videoBackup || ![prepared.client isEqualToString:@"TubeRepair"])) {
        [videoBackup release];
        videoBackup = [prepared retain];
    }
    [prepared release];
    prepared = nil;
    reusedAudio = audioRetried = NO;
    if (!wasFailed && videoBackup.expires > [NSDate timeIntervalSinceReferenceDate]+10) {
        if (audioMode && videoBackup.audioList && videoBackup.audioFormat) {
            prepared = [videoBackup retain];
            reusedAudio = YES;
            TLImportantLog(@"Switching to existing AAC position=%.2f", switchTime);
        } else if (!audioMode && videoBackup.requestedHeight == TLResolution() && videoBackup.tier == TLQualityTier() &&
                   [videoBackup.videoSettings isEqual:TLVideoSettings()]) {
            prepared = [videoBackup retain];
        }
    }
    playWhenReady = resume;
    poster.hidden = NO;
    if (resume) [self start];
    else if (prepared) [self restorePoster];
    else [self resolve];
}

- (void)startAudio {
    if (starting || audioMode) return;
    playWhenReady = YES;
    [self switchMode];
}

- (void)setFailure:(NSString *)text {
    [failureText release];
    failureText = [text copy];
}

- (void)restorePoster {
    if (page != Detail || starting || playback || playWhenReady) return;
    [playSpinner stopAnimating];
    if (!poster.image) poster.image = smallImage ?: placeholder();
    poster.hidden = NO;
    if (player.superview == playerPanel) [playerPanel sendSubviewToBack:player];
    play.hidden = NO;
    [self updatePlayTitle];
}

- (void)playbackEnded:(TLPlaybackOutcome)outcome {
    if (!starting) return;
    starting = NO;
    BOOL failed = outcome == TLPlaybackError;
    BOOL ambiguous = outcome == TLPreloadExit;
    if (failed) TLRejectStream(input, prepared, TLBadVideo);
    if (outcome == TLAudioError) {
        [player discardCache];
        if ((reusedAudio || prepared.directAudio) && !audioRetried && (visible || hiddenPlayback) && ![app() backgrounded]) {
            audioRetried = YES;
            reusedAudio = NO;
            switchTime = [player lastAudioPosition];
            switchPaused = [player wasAudioPaused];
            playWhenReady = YES;
            [self resolve];
            return;
        }
    }
    replay = outcome == TLCompleted;
    unavailable = failed || ambiguous || outcome == TLNetworkError || outcome == TLAudioError;
    BOOL repair = [prepared.client isEqualToString:@"TubeRepair"];
    BOOL hasRepair = TLCanUseRepair(route) && [[defaults() stringForKey:@"TubeRepairURL"] length];
    if (repair && !audioMode && TLRetryOnDevice(route, outcome, deviceRetried) &&
        (visible || hiddenPlayback) && ![app() backgrounded]) {
        deviceRetried = YES;
        retry = NO;
        playWhenReady = YES;
        TLImportantLog(@"TubeRepair playback failed, trying on-device clients");
        [self resolve];
        return;
    }
    if (TLTryRepair(outcome, TLArmv6(), route.repairTried, hasRepair) && visible && ![app() backgrounded]) {
        playWhenReady = YES;
        playback = [[TLJob repair:input route:route delegate:self] retain];
        [playSpinner startAnimating];
        return;
    }
    BOOL audioAvailable = !audioMode && (prepared.videoList || videoBackup.videoList || repair || deviceRetried);
    TLAudioFallback fallback = TLChooseAudio(outcome, TLArmv6(), audioAvailable, [defaults() boolForKey:@"AutoAudio"]);
    if (deviceRetried && TLArmv6() && !audioMode && outcome == TLNetworkError) fallback = TLOfferAudio;
    offerAudio = fallback != TLNoAudioFallback;
    if (fallback == TLStartAudio && visible && ![app() backgrounded]) {
        [self startAudio];
        return;
    }
    if (failed && !deviceRetried && !TLArmv6() && visible && ![app() backgrounded] &&
        ((!retried && ([prepared.alternatives count] || (!retry && !repair))) || hasRepair)) {
        if (retried || (retry && ![prepared.alternatives count])) prepared.alternatives = [NSArray array];
        retried = retry = YES;
        playWhenReady = YES;
        [self resolve];
        return;
    }
    if (replay && (hiddenPlayback || loop)) [app() refreshPlayback];
    else [app() endPage:self];
    NSString *error = nil;
    if (failed) error = @"This device could not play the video.";
    if (ambiguous) error = @"Playback stopped before loading.";
    if (outcome == TLNetworkError) error = @"The video stream was interrupted.";
    if (outcome == TLAudioError) error = @"The audio could not be played.";
    [self setFailure:error];
    [self restorePoster];
    [app() layoutStatusBar];
    // The system player sometimes finishes its fullscreen transition after the notification.
    [self performSelector:@selector(restorePoster) withObject:nil afterDelay:0.35];
    if (replay && loop && (visible || hiddenPlayback) && ![app() backgrounded])
        [self performSelector:@selector(restartLoop) withObject:nil afterDelay:0.4];
}

- (void)job:(TLJob *)job preview:(NSArray *)videos {
    if (job != request || !visible || refreshHeader.refreshing || loadingPage || musicOnly || ![videos count]) return;
    if (self.tableView.dragging || self.tableView.decelerating || [items isEqualToArray:videos]) return;
    [self showStatus:nil loading:NO retry:NO];
    [self setItems:videos];
}

- (void)job:(TLJob *)job verified:(NSDictionary *)item {
    if (job != verification || !visible) return;
    if (![items count]) [self showStatus:nil loading:NO retry:NO];
    [self setItems:[items arrayByAddingObject:item]];
}

- (void)deliverThumbnail:(UIImage *)image key:(NSString *)key cacheKey:(NSString *)cacheKey {
    UITableView *table = [self listTable];
    NSUInteger columns = [self columns];
    NSMutableSet *visibleKeys = [NSMutableSet set];
    NSMutableArray *waiting = [NSMutableArray array];
    for (UITableViewCell *cell in [table visibleCells]) {
        NSIndexPath *path = [table indexPathForCell:cell];
        if (!path || (page == Detail && path.section == 0) || [self isPrevious:path] || [self isMore:path]) continue;
        BOOL grid = [cell isKindOfClass:[TLGridCell class]];
        if (grid != (columns > 1)) continue;
        NSInteger first = (path.row - ([previousPages count] ? 1 : 0)) * (NSInteger)columns;
        for (NSUInteger i = 0; i < columns; i++) {
            NSUInteger index = first + i;
            if (index >= [items count]) break;
            id item = [items objectAtIndex:index];
            if (![item isKindOfClass:[NSDictionary class]] || [input isEqualToString:Channels]) continue;
            NSString *identifier = [item objectForKey:@"id"];
            if (!identifier) continue;
            [visibleKeys addObject:[self imageKey:identifier]];
            if ([identifier isEqualToString:key]) {
                if (grid) [(TLGridCell *)cell setThumbnail:image ?: gridPlaceholder() column:i];
                else cell.imageView.image = image ?: placeholder();
            } else if (grid ? [(TLGridCell *)cell needsThumbnail:i] :
                       (!cell.imageView.image || cell.imageView.image == placeholder())) {
                [waiting addObject:identifier];
            }
        }
    }
    // Keep the decoded cache bounded even when the viewport shows more than 16 tiles.
    NSUInteger capacity = columns > 1 ? 16 : pad() ? 24 : 8;
    if ([imageOrder count] >= capacity) {
        NSString *victim = nil;
        for (NSString *candidate in imageOrder) {
            if (![visibleKeys containsObject:candidate]) {
                victim = candidate;
                break;
            }
        }
        if (victim) {
            [images removeObjectForKey:victim];
            [imageOrder removeObject:victim];
        }
    }
    if ([imageOrder count] < capacity) {
        [imageOrder addObject:cacheKey];
        [images setObject:image ?: (id)[NSNull null] forKey:cacheKey];
    }
    for (NSString *identifier in waiting) {
        if ([loading count] >= 2) break;
        [self thumbnail:identifier];
    }
}

- (void)job:(TLJob *)job finished:(id)result {
    if (job == verification) {
        [verification release];
        verification = nil;
        [self showStatus:nil loading:NO retry:NO];
        [[self listTable] reloadData];
        if (![items count] && ![currentPage hasNext] && page != Detail)
            [self showStatus:@"No music videos found" loading:NO retry:NO];
        return;
    }
    if (job == posterJob) {
        [posterJob release];
        posterJob = nil;
        UIImage *image = result ? [UIImage imageWithData:result] : nil;
        if (image && image.size.width == (pad() ? 640 : 320) && image.size.height == (pad() ? 480 : 180)) {
            poster.image = image;
            [player setAudioImage:image];
            [player publishPlayback];
        }
        return;
    }
    if (job.action == TLThumbnail || job.action == TLGridThumbnail) {
        NSString *cacheKey = [self imageKey:job.input];
        if ([loading objectForKey:cacheKey] != job) return;
        [loading removeObjectForKey:cacheKey];
        UIImage *image = result ? [UIImage imageWithData:result] : nil;
        CGSize expected = job.action == TLGridThumbnail ? CGSizeMake(320, 180) : CGSizeMake(120, 90);
        if (!CGSizeEqualToSize(image.size, expected)) image = nil;
        if (page == Detail && [job.input isEqualToString:input]) {
            if (image) {
                [smallImage release];
                smallImage = [image retain];
                if (poster.image.size.width <= 120) {
                    poster.image = image;
                    [player setAudioImage:image];
                    [player publishPlayback];
                }
            }
            [app() refreshPlayback];
        }
        if (!image && result) TLImportantLog(@"thumbnail decode failed video=%@", job.input);
        [self deliverThumbnail:image key:job.input cacheKey:cacheKey];
        return;
    }
    if (job == playback) {
        TLAction kind = job.action;
        int failure = job.playbackFailure;
        BOOL filtered = job.profileRejected && !audioMode;
        if (!audioMode) route = job.route;
        else if (job.route.kind == TLVideoLive) route.kind = TLVideoLive;
        if (route.kind == TLVideoLive) [video setObject:[NSNumber numberWithBool:YES] forKey:@"recording"];
        BOOL verificationRequired = job.playerAccess == TLAccessNeedsVerification &&
                                    (!failure || failure == TLQualityUnavailable);
        [playback release];
        playback = nil;
        if (kind == TLRepair && !result && !filtered) {
            starting = YES;
            playWhenReady = NO;
            [self playbackEnded:TLPlaybackError];
            return;
        }
        if (kind == TLRepair && prepared.videoList) {
            [videoBackup release];
            videoBackup = [prepared retain];
        }
        [prepared release];
        prepared = [result retain];
        if (prepared) {
            if (!audioMode && ![prepared.videoSettings isEqual:TLVideoSettings()]) {
                retry = deviceRetried = NO;
                [self resolve];
                return;
            }
            TLImportantLog(@"stream selected video=%@ client=%@ format=%@", input, prepared.client, prepared.format);
            if ([prepared.duration length]) {
                [video setObject:prepared.duration forKey:@"duration"];
                [self layoutDetail];
            }
        }
        if (prepared && playWhenReady && (visible || hiddenPlayback) && ![app() backgrounded]) [self startPrepared];
        else {
            if (playWhenReady) [self resetPlayback];
            [playSpinner stopAnimating];
            play.hidden = NO;
            [play setTitle:prepared ? @"Play" : @"Retry" forState:UIControlStateNormal];
            [self layoutDetail];
            if (!prepared) {
                unavailable = YES;
                TLImportantLog(@"stream unavailable video=%@ reason=%s", input, verificationRequired ?
                               "YouTube verification required" : failure ? TLPairResult(failure) : "no compatible rendition");
                NSString *reason = failure ?
                    [NSString stringWithFormat:@"Unable to play this video (%s).", TLPairResult(failure)] :
                    @"No compatible video with sound is available. Please try again.";
                if (audioMode) reason = @"No compatible audio is available.";
                else if (failure == TLQualityUnavailable)
                    reason = [NSString stringWithFormat:@"%dp is unavailable for this video.", TLResolution()];
                if (verificationRequired) reason = @"YouTube requires sign-in or playback verification.";
                if (filtered) reason = failure == TLUnverifiedProfile ?
                    @"Baseline profile could not be verified." : @"Main and High profiles are disabled.";
                offerAudio = TLArmv6() && (filtered || deviceRetried) && !audioMode;
                if (offerAudio && visible && ![app() backgrounded] && [defaults() boolForKey:@"AutoAudio"]) {
                    [self startAudio];
                    return;
                }
                [self setFailure:reason];
                [self updatePlayTitle];
                playWhenReady = NO;
            }
        }
        return;
    }
    if (job != request) return;
    TLAction action = job.action;
    [request release];
    request = nil;
    if (refreshHeader.refreshing) {
        [refreshHeader finish:self.tableView];
        if (!result) {
            alert(@"Could not refresh. Pull down to retry.");
            return;
        }
        [self resetPages];
        [self cancelThumbnails];
    }
    [self showStatus:nil loading:NO retry:NO];
    if (loadingPage) {
        loadingPage = NO;
        if (!result) {
            [[self listTable] reloadData];
            alert(@"Could not load more videos. Tap Load more\u2026 to retry.");
        } else if (![[result items] count] && ![result hasNext]) {
            [self showPage:[currentPage pageWithoutContinuation] forward:NO];
        } else [self showPage:result forward:YES];
        return;
    }
    if (page == Detail) {
        for (NSString *key in [NSArray arrayWithObjects:@"title", @"author", @"description", @"channel", @"date", @"likes", nil])
            if ([[result objectForKey:key] length]) [video setObject:[result objectForKey:key] forKey:key];
        [token release];
        token = [[result objectForKey:@"comments"] copy];
        [self layoutDetail];
        [player publishPlayback];
        [app() refreshPlayback];
        [infoTable reloadData];
        [firstRelated release];
        firstRelated = [[result objectForKey:@"related"] retain];
        if (playedVideo) rememberRelated(input, firstRelated);
        [self showPage:firstRelated forward:NO];
    } else {
        if (action == TLFeed || action == TLSearch || action == TLShorts)
            [self showPage:result forward:NO];
        else [self setItems:result];
        if (!verification && ![items count] && ![currentPage hasNext] && action != TLSuggest) {
            NSString *text = !result ? @"Could not load" : page == Comments ? @"No comments available" : @"Nothing here";
            [self showStatus:text loading:NO retry:!result];
        }
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    if (infoTable && table == self.tableView) return 0;
    return page == Detail && !(relatedTable && table == infoTable) ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if (table == infoTable && relatedTable) return 1;
    if (page == Detail && section == 0) return table == relatedTable ? 0 : 1;
    if (showingRecent && [items count]) return [items count]+1;
    return [self videoRowCount] + ([previousPages count] ? 1 : 0) + ([currentPage hasNext] && !verification ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if (showingRecent && [items count]) return @"Recent searches";
    return page == Detail && section == 1 && ([items count] || [currentPage hasNext]) ? @"Related videos" : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)path {
    if ((page == Detail && path.section == 0) || showingRecent || [self isPrevious:path] || [self isMore:path]) return 44;
    if (page == Settings || page == About || page == Library || page == Interval) {
        CGFloat width = table.bounds.size.width - (pad() ? 100 : 40);
        if (page == About) {
            NSArray *entry = [items objectAtIndex:path.row];
            CGFloat titleWidth = [[entry objectAtIndex:0] sizeWithFont:[UIFont boldSystemFontOfSize:17]].width;
            CGFloat valueWidth = MAX(1, width - titleWidth - 14);
            CGSize size = [[entry objectAtIndex:1] sizeWithFont:[UIFont systemFontOfSize:15]
                constrainedToSize:CGSizeMake(valueWidth, 1000) lineBreakMode:UILineBreakModeWordWrap];
            return MAX(44, ceil(size.height) + 12);
        }
        NSString *title = [items objectAtIndex:path.row];
        BOOL mode = [title isEqualToString:@"Fullscreen Player"];
        BOOL toggle = [self settingKey:title] != nil;
        CGFloat accessory = mode ? 144 : toggle ? 94 : 24;
        UIFont *font = [UIFont boldSystemFontOfSize:(!pad() && (mode || [title isEqualToString:@"Show Shorts in Search"])) ? 15 : 17];
        CGSize size = [title sizeWithFont:font constrainedToSize:CGSizeMake(MAX(1, width-accessory-8), 1000)
                            lineBreakMode:UILineBreakModeWordWrap];
        return MAX(44, ceil(size.height) + 12);
    }
    if (page == Search && [[self itemAtPath:path] isKindOfClass:[NSString class]]) return 44;
    if ([self columns] > 1) return floor((table.bounds.size.width/[self columns] - 20)*9/16) + 82;
    if (page != Comments) return table.rowHeight;
    commentsWidth = table.bounds.size.width;
    NSString *text = [[items objectAtIndex:path.row] objectForKey:@"text"];
    CGFloat width = MAX(1, table.bounds.size.width-30);
    CGSize size = [text sizeWithFont:[UIFont systemFontOfSize:15] constrainedToSize:CGSizeMake(width, 1000000)
                       lineBreakMode:UILineBreakModeWordWrap];
    return ceil(size.height) + 46;
}

- (void)openVideo:(NSDictionary *)item {
    id image = [images objectForKey:[self imageKey:[item objectForKey:@"id"]]];
    if (![image isKindOfClass:[UIImage class]]) image = nil;
    [app() open:[[[TLPage alloc] initVideo:item thumbnail:image] autorelease]];
}

- (void)openTile:(UIButton *)sender {
    if ((NSUInteger)sender.tag < [items count]) [self openVideo:[items objectAtIndex:sender.tag]];
}

- (void)fillGrid:(TLGridCell *)cell path:(NSIndexPath *)path {
    NSUInteger count = [self columns];
    NSUInteger first = (path.row - ([previousPages count] ? 1 : 0))*count;
    for (NSUInteger i = 0; i < 4; i++) {
        NSUInteger index = first+i;
        NSDictionary *item = i < count && index < [items count] ? [items objectAtIndex:index] : nil;
        NSString *key = [item objectForKey:@"id"];
        id image = key ? [images objectForKey:[self imageKey:key]] : nil;
        if (key && !image) [self thumbnail:key];
        if (item && ![image isKindOfClass:[UIImage class]]) image = gridPlaceholder();
        [cell setColumn:i count:count item:item image:image index:index target:self];
    }
}

- (NSString *)imageKey:(NSString *)key {
    return [self columns] > 1 ? [@"grid:" stringByAppendingString:key] : key;
}

- (void)thumbnail:(NSString *)key {
    if (!visible || !key) return;
    NSString *cacheKey = [self imageKey:key];
    if ([images objectForKey:cacheKey]) {
        [imageOrder removeObject:cacheKey];
        [imageOrder addObject:cacheKey];
        return;
    }
    if ([loading count] >= 2 || [loading objectForKey:cacheKey]) return;
    TLAction kind = [self columns] > 1 ? TLGridThumbnail : TLThumbnail;
    [loading setObject:[TLJob start:kind input:key delegate:self] forKey:cacheKey];
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    if ([self columns] > 1 && !(page == Detail && path.section == 0) &&
        ![self isPrevious:path] && ![self isMore:path]) {
        TLGridCell *grid = (TLGridCell *)[table dequeueReusableCellWithIdentifier:@"grid"];
        if (!grid) grid = [[[TLGridCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"grid"] autorelease];
        [self fillGrid:grid path:path];
        return grid;
    }
    if (page == Comments) {
        TLCommentCell *cell = (TLCommentCell *)[table dequeueReusableCellWithIdentifier:@"comment"];
        if (!cell) cell = [[[TLCommentCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"comment"] autorelease];
        [cell setComment:[items objectAtIndex:path.row]];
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
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.lineBreakMode = UILineBreakModeWordWrap;
        }
        NSArray *entry = [items objectAtIndex:path.row];
        cell.textLabel.text = [entry objectAtIndex:0];
        cell.detailTextLabel.text = [entry objectAtIndex:1];
        return cell;
    }
    BOOL valueRow = page == Library || (page == Settings && [[self itemAtPath:path] isEqual:@"Skip Interval"]);
    NSString *identifier = valueRow ? @"value" : @"row";
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:identifier];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:valueRow ? UITableViewCellStyleValue1 : UITableViewCellStyleSubtitle
                                             reuseIdentifier:identifier] autorelease];
    if (valueRow) {
        cell.detailTextLabel.textAlignment = UITextAlignmentRight;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:15];
    }
    BOOL heading = page == Library || page == Settings || page == Interval || (page == Detail && path.section == 0);
    cell.textLabel.font = heading ? [UIFont boldSystemFontOfSize:17] : [UIFont systemFontOfSize:15];
    BOOL grouped = page == Settings || page == Library || page == Interval;
    cell.textLabel.numberOfLines = grouped ? 0 : 2;
    cell.textLabel.lineBreakMode = grouped ? UILineBreakModeWordWrap : UILineBreakModeTailTruncation;
    cell.textLabel.textAlignment = UITextAlignmentLeft;
    cell.textLabel.textColor = [UIColor blackColor];
    cell.detailTextLabel.text = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleBlue;
    if (page == Detail && path.section == 0) {
        cell.imageView.image = nil;
        cell.textLabel.text = [token length] ? @"Comments" : (request && !loadingPage) ? @"Comment" : @"Comments unavailable";
        if ([token length]) cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        else cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (showingRecent && path.row == (NSInteger)[items count]) {
        cell.imageView.image = nil;
        cell.textLabel.text = @"Clear recent searches";
        cell.textLabel.textAlignment = UITextAlignmentCenter;
        cell.textLabel.textColor = [UIColor grayColor];
        return cell;
    }
    if ([self isPrevious:path] || [self isMore:path]) {
        cell.imageView.image = nil;
        BOOL back = [self isPrevious:path];
        cell.textLabel.text = back ? @"Previous" : loadingPage ? @"Loading\u2026" : @"Load more\u2026";
        cell.textLabel.font = [UIFont boldSystemFontOfSize:16];
        if (!back && loadingPage) cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    id item = [self itemAtPath:path];
    if ([item isKindOfClass:[NSString class]]) {
        cell.imageView.image = nil;
        cell.textLabel.text = item;
        if (page == Library) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            if ([item isEqualToString:History] || [item isEqualToString:Later])
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)[library(item) count]];
        }
        if (page == Interval) {
            if ([item intValue] == [defaults() integerForKey:@"SkipInterval"])
                cell.accessoryType = UITableViewCellAccessoryCheckmark;
        } else if (page == Settings && [item isEqualToString:@"Fullscreen Player"]) {
            UISegmentedControl *mode = [[[UISegmentedControl alloc] initWithItems:
                [NSArray arrayWithObjects:@"System", @"Custom", nil]] autorelease];
            mode.frame = CGRectMake(0, 0, 144, 32);
            mode.selectedSegmentIndex = [defaults() boolForKey:@"CustomFullscreen"] ? 1 : 0;
            [mode addTarget:self action:@selector(changeFullscreen:) forControlEvents:UIControlEventValueChanged];
            cell.textLabel.font = [UIFont boldSystemFontOfSize:pad() ? 17 : 15];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryView = mode;
        } else if (page == Settings && ([item isEqualToString:@"About"] || [item isEqualToString:@"Diagnostic Log"] ||
                                          [item isEqualToString:@"Advanced"] ||
                                          [item isEqualToString:@"Skip Interval"])) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            if ([item isEqualToString:@"Skip Interval"])
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld seconds", (long)[defaults() integerForKey:@"SkipInterval"]];
        } else if (page == Settings) {
            if (!pad() && [item isEqualToString:@"Show Shorts in Search"])
                cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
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
        if (channel) cell.imageView.image = nil;
        else {
            cell.detailTextLabel.text = TLVideoSubtitle(item);
            NSString *key = [item objectForKey:@"id"];
            id image = [images objectForKey:[self imageKey:key]];
            UIImage *thumb = image && image != [NSNull null] ? image : placeholder();
            if (cell.imageView.image != thumb) cell.imageView.image = thumb;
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
    return nil;
}

- (void)changeFullscreen:(UISegmentedControl *)mode {
    [defaults() setBool:mode.selectedSegmentIndex == 1 forKey:@"CustomFullscreen"];
}

- (void)change:(UISwitch *)toggle {
    NSString *key = [self settingKey:[items objectAtIndex:toggle.tag]];
    [defaults() setBool:toggle.on forKey:key];

}

- (void)clearHistory {
    UIAlertView *prompt = [[[UIAlertView alloc] initWithTitle:@"Clear all History?"
        message:@"This removes every video from History, including other pages."
        delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Clear All", nil] autorelease];
    [prompt show];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)index {
    if (index == alertView.cancelButtonIndex) return;
    if (page == Local && [input isEqualToString:History]) {
        [self cancelRequest];
        [self resetPages];
        [self clearImages];
        [defaults() removeObjectForKey:History];
        [defaults() removeObjectForKey:HistoryRelated];
        [self setItems:nil];
        self.navigationItem.rightBarButtonItem.enabled = NO;
        [self showStatus:@"Nothing here" loading:NO retry:NO];
        return;
    }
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
        if ([token length]) [self openComments];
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
    if ([self columns] > 1) return;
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
    } else if (page == Library) {
        Page kind = [item isEqualToString:@"Settings"] ? Settings : Local;
        [app() open:[[[TLPage alloc] initWithPage:kind title:item value:item] autorelease]];
    } else if (page == Search && [item isKindOfClass:[NSString class]]) {
        search.text = item;
        [self searchBarSearchButtonClicked:search];
    } else if ([input isEqualToString:Channels]) {
        [app() open:[[[TLPage alloc] initWithPage:Browse title:[item objectForKey:@"author"] value:[item objectForKey:@"channel"]] autorelease]];
    } else if ([item isKindOfClass:[NSDictionary class]]) {
        [self openVideo:item];
    }
}
@end

@interface TLPlaybackWindow : UIWindow
@end

@implementation TLPlaybackWindow
- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (void)remoteControlReceivedWithEvent:(UIEvent *)event {
    if (event.type != UIEventTypeRemoteControl) return;
    [app() handleRemote:event.subtype];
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

- (void)open:(TLPage *)page {
    UINavigationController *stack = (UINavigationController *)container.selectedViewController;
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

- (void)layoutStatusBar {
    if (!window || !container || [[activePage player] usingSystemFullscreen]) return;
    UINavigationController *stack = (UINavigationController *)container.selectedViewController;
    if (customFullscreenActive && !stack.navigationBarHidden)
        [stack setNavigationBarHidden:YES animated:NO];
    if (customFullscreenActive) stack.navigationBar.hidden = YES;
    UIApplication *application = [UIApplication sharedApplication];
    if (application.statusBarHidden != customFullscreenActive) {
        if ([application respondsToSelector:@selector(setStatusBarHidden:withAnimation:)])
            [application setStatusBarHidden:customFullscreenActive withAnimation:UIStatusBarAnimationNone];
        else [application setStatusBarHidden:customFullscreenActive animated:NO];
    }
    UIView *root = container.view;
    if (root.superview != window) return;
    CGRect frame = window.bounds;
    if (!customFullscreenActive) {
        CGRect status = [window convertRect:application.statusBarFrame fromWindow:nil];
        CGRect overlap = CGRectIntersection(frame, status);
        if (CGRectIsEmpty(overlap)) return;
        if (CGRectGetWidth(overlap) >= CGRectGetHeight(overlap)) {
            frame.size.height -= overlap.size.height;
            if (CGRectGetMinY(overlap) == CGRectGetMinY(frame)) frame.origin.y += overlap.size.height;
        } else {
            frame.size.width -= overlap.size.width;
            if (CGRectGetMinX(overlap) == CGRectGetMinX(frame)) frame.origin.x += overlap.size.width;
        }
        // Newer navigation controllers already reserve the status bar in their own layout.
        UINavigationBar *bar = stack.navigationBar;
        if (bar.window && !CGRectIntersectsRect([bar convertRect:bar.bounds toView:window], status) &&
            CGRectEqualToRect(root.frame, window.bounds)) return;
    }
    if (!CGRectEqualToRect(root.frame, frame)) {
        root.frame = frame;
        [root setNeedsLayout];
    }
}

- (void)statusBarChanged:(NSNotification *)note {
    [self layoutStatusBar];
}

- (void)setCustomFullscreenActive:(BOOL)active {
    customFullscreenActive = active;
    UINavigationController *stack = (UINavigationController *)container.selectedViewController;
    [stack setNavigationBarHidden:active animated:NO];
    stack.navigationBar.hidden = active;
    [self layoutStatusBar];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(layoutStatusBar) object:nil];
    if (!active) [self performSelector:@selector(layoutStatusBar) withObject:nil afterDelay:0.2];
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

- (CGRect)miniFrame {
    UIView *host = container.view;
    UITabBar *bar = container.tabBar;
    CGFloat bottom = CGRectGetMaxY(host.bounds);
    if (!bar.hidden && bar.superview) {
        CGRect tabs = [bar convertRect:bar.bounds toView:host];
        bottom = MIN(bottom, CGRectGetMinY(tabs));
    }
    return CGRectMake(0, bottom-52, host.bounds.size.width, 52);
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
    // The row stays on the tab controller while the navigation stack changes.
    [self reserveHeight:0];
    currentPanel = nil;
}

- (void)detachMini {
    if (miniVisible) return;
    nowPlaying.hidden = YES;
    [nowPlaying removeFromSuperview];
    [miniSpinner stopAnimating];
    miniThumbnail.image = nil;
    miniTitle.text = miniChannel.text = nil;
}

- (void)closePlayback {
    [activePage resetPlayback];
}

- (void)togglePlayback {
    [activePage togglePlayback];
}

- (void)handleRemote:(UIEventSubtype)command {
    if (!activePage) return;
    BOOL playing = [[activePage player] playing];
    if (command == UIEventSubtypeRemoteControlTogglePlayPause ||
        (command == UIEventSubtypeRemoteControlPlay && !playing) ||
        (command == UIEventSubtypeRemoteControlPause && playing)) [activePage togglePlayback];
    else if (command == UIEventSubtypeRemoteControlStop) [activePage resetPlayback];
}

- (void)returnToVideo {
    if (!activePage) return;
    UINavigationController *stack = activePage.navigationController;
    if (stack) {
        container.selectedViewController = stack;
        [stack popToViewController:activePage animated:YES];
    } else {
        stack = (UINavigationController *)container.selectedViewController;
        [stack pushViewController:activePage animated:YES];
    }
}

- (void)refreshPlayback {
    if (activePage && currentPanel && currentPanel != activePage && ![activePage canKeepPlayback]) {
        [activePage resetPlayback];
        return;
    }
    if (activePage && !currentPanel) return;
    BOOL show = activePage && currentPanel != activePage;
    [self reserveHeight:show ? 52 : 0];
    if (!show) {
        BOOL returning = miniVisible && activePage && currentPanel == activePage;
        miniVisible = NO;
        if (returning) {
            [UIView beginAnimations:nil context:nil];
            [UIView setAnimationDuration:0.25];
            [UIView setAnimationBeginsFromCurrentState:YES];
            CGRect frame = nowPlaying.frame;
            frame.origin.y = CGRectGetMaxY(container.view.bounds);
            nowPlaying.frame = frame;
            [UIView commitAnimations];
            [self performSelector:@selector(detachMini) withObject:nil afterDelay:0.25];
        } else if (!activePage) [self detachMini];
        return;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(detachMini) object:nil];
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
        returnButton = [[[TLReturnControl alloc] initWithFrame:CGRectZero] autorelease];
        returnButton.isAccessibilityElement = YES;
        returnButton.accessibilityTraits = UIAccessibilityTraitButton;
        returnButton.accessibilityLabel = @"Return to video";
        [returnButton addTarget:self action:@selector(returnToVideo) forControlEvents:UIControlEventTouchUpInside];
        [nowPlaying addSubview:returnButton];
        pauseButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [pauseButton addTarget:self action:@selector(togglePlayback) forControlEvents:UIControlEventTouchUpInside];
        [nowPlaying addSubview:pauseButton];
        miniSpinner = [[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite] autorelease];
        miniSpinner.hidesWhenStopped = YES;
        [nowPlaying addSubview:miniSpinner];
        closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [closeButton addTarget:self action:@selector(closePlayback) forControlEvents:UIControlEventTouchUpInside];
        closeButton.accessibilityLabel = @"Close";
        [closeButton setImage:TLPlaybackIcon(TLCloseIcon) forState:UIControlStateNormal];
        [nowPlaying addSubview:closeButton];
    }
    UIView *host = container.view;
    BOOL entering = !miniVisible;
    miniVisible = YES;
    if (nowPlaying.superview != host) [host addSubview:nowPlaying];
    nowPlaying.hidden = NO;
    CGRect frame = [self miniFrame];
    if (entering) {
        nowPlaying.frame = CGRectMake(0, CGRectGetMaxY(host.bounds), frame.size.width, 52);
        [UIView beginAnimations:nil context:nil];
        [UIView setAnimationDuration:0.25];
        [UIView setAnimationBeginsFromCurrentState:YES];
    }
    if (!CGRectEqualToRect(nowPlaying.frame, frame)) nowPlaying.frame = frame;
    if (entering) [UIView commitAnimations];
    CGFloat width = host.bounds.size.width;
    miniTitle.frame = CGRectMake(72, 5, MAX(0, width-164), 22);
    miniChannel.frame = CGRectMake(72, 26, MAX(0, width-164), 20);
    returnButton.frame = CGRectMake(0, 0, width-88, 52);
    pauseButton.frame = CGRectMake(width-88, 4, 44, 44);
    miniSpinner.center = pauseButton.center;
    closeButton.frame = CGRectMake(width-44, 4, 44, 44);
    miniThumbnail.image = [activePage videoThumbnail];
    miniTitle.text = [activePage videoTitle];
    miniChannel.text = [activePage videoChannel];
    BOOL waiting = [activePage buffering];
    pauseButton.hidden = waiting;
    if (waiting) [miniSpinner startAnimating];
    else [miniSpinner stopAnimating];
    BOOL playing = [[activePage player] playing], ended = [activePage replaying];
    pauseButton.accessibilityLabel = ended ? @"Replay" : playing ? @"Pause" : @"Play";
    [pauseButton setImage:TLPlaybackIcon(ended ? TLReplayIcon : playing ? TLPauseIcon : TLPlayIcon)
                 forState:UIControlStateNormal];
    [host bringSubviewToFront:nowPlaying];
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
    [self layoutStatusBar];
    [activePage restartLoop];
    [[activePage player] publishPlayback];
    [self performSelector:@selector(layoutStatusBar) withObject:nil afterDelay:0.15];
    [self refreshPlayback];
    [activePage restorePoster];
}

- (void)applicationWillTerminate:(UIApplication *)application {
    [activePage resetPlayback];
}

- (void)applicationDidFinishLaunching:(UIApplication *)application {
    previousExceptionHandler = NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(logUncaughtException);
    [defaults() registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"Autoplay", [NSNumber numberWithInt:10], @"SkipInterval",
        [NSNumber numberWithBool:NO], @"ShowShortsInSearch",
        [NSNumber numberWithBool:YES], @"verifyTLS",
        [NSNumber numberWithBool:TLDefaultPreferRepair(TLArmv6(), [UIDevice currentDevice].systemVersion)], @"PreferTubeRepair",
        [NSNumber numberWithBool:[MPMoviePlayerController instancesRespondToSelector:@selector(view)]], @"CustomFullscreen",
        [NSNumber numberWithBool:pad() && TLHardwareTier() != TLStandard], @"HDPlayback",
        [NSNumber numberWithBool:TLBackgroundSupported()], @"BackgroundPlayback", nil]];
    logDevice();
    window = [[TLPlaybackWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    NSString *saved = [defaults() stringForKey:@"TubeRepairURL"];
    NSString *converted = TLRepairTemplate(saved);
    if (saved && ![saved isEqualToString:converted]) [defaults() setObject:converted forKey:@"TubeRepairURL"];
    [defaults() removeObjectForKey:@"ForceHLS"];
    [defaults() removeObjectForKey:@"MiniAudio"];
    container = [[UITabBarController alloc] init];
    NSMutableArray *stacks = [NSMutableArray arrayWithCapacity:5];
    for (NSUInteger i = 0; i < [destinations() count]; i++) {
        TLPage *page = [self destination:i];
        UINavigationController *stack = [[UINavigationController alloc] initWithRootViewController:page];
        stack.tabBarItem = [[[UITabBarItem alloc] initWithTitle:page.title image:tabImage(page.title) tag:i] autorelease];
        [stacks addObject:stack];
        [stack release];
    }
    container.viewControllers = stacks;
    container.selectedIndex = 0;
    if ([window respondsToSelector:@selector(setRootViewController:)]) window.rootViewController = container;
    else {
        container.view.frame = [[UIScreen mainScreen] applicationFrame];
        container.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [window addSubview:container.view];
    }
    [window makeKeyAndVisible];
    if (TLBackgroundSupported() && [application respondsToSelector:@selector(beginReceivingRemoteControlEvents)]) {
        [application beginReceivingRemoteControlEvents];
        [window becomeFirstResponder];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(statusBarChanged:)
        name:UIApplicationDidChangeStatusBarFrameNotification object:nil];
}

- (BOOL)application:(UIApplication *)application handleOpenURL:(NSURL *)url {
    NSString *value = [url absoluteString];
    if (![value hasPrefix:@"tubie:watch/"] && ![value hasPrefix:@"tubie:short/"]) return NO;
    NSString *key = [value substringFromIndex:12];
    if (!TLVideoID(key)) return NO;
    NSDictionary *item = [NSDictionary dictionaryWithObjectsAndKeys:key, @"id",
        [NSNumber numberWithBool:[value hasPrefix:@"tubie:short/"]], @"short", nil];
    [self open:[[[TLPage alloc] initVideo:item thumbnail:nil] autorelease]];
    return YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[activePage player] stop];
    [activePage release];
    [nowPlaying release];
    [window release];
    [container release];
    [super dealloc];
}
@end

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int code = UIApplicationMain(argc, argv, nil, @"TLApp");
    [pool drain];
    return code;
}
