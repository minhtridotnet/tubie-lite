#import "Player.h"
#import "YouTube.h"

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

typedef enum { Menu, Library, Browse, Shorts, Search, Local, Settings, Detail, Comments } Page;

static NSArray *destinations(void) {
    return [NSArray arrayWithObjects:@"Home", Channels, @"Shorts", @"Search", @"Library", nil];
}

@interface TLPage : UITableViewController <TLJobDelegate, TLPlayerDelegate, UISearchBarDelegate> {
    Page page;
    NSString *input, *token, *query;
    NSMutableDictionary *video;
    NSArray *items;
    NSMutableDictionary *images, *loading;
    TLJob *request, *playback;
    TLPlayer *player;
    UIImageView *poster;
    UISearchBar *search;
    UIButton *play;
    UILabel *titleLabel, *descriptionLabel;
    UIPopoverController *popover;
    BOOL retry, visible;
}
- (id)initWithPage:(Page)kind title:(NSString *)title value:(NSString *)value;
- (id)initVideo:(NSDictionary *)item;
@end

@interface TLApp : NSObject <UIApplicationDelegate> {
    UIWindow *window;
    UINavigationController *navigation, *sidebar;
    UIViewController *container;
}
- (void)open:(TLPage *)page;
- (void)selectDestination:(NSUInteger)index;
@end

static TLApp *app(void) {
    return (TLApp *)[[UIApplication sharedApplication] delegate];
}

static BOOL pad(void) {
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad;
}

@interface TLPage ()
- (void)buildDetail;
- (void)layoutDetail;
- (void)clearImages;
- (void)resolve;
- (void)thumbnail:(NSString *)key;
- (void)cancelRequest;
- (void)loadIfNeeded;
@end

@implementation TLPage
- (id)initWithPage:(Page)kind title:(NSString *)title value:(NSString *)value {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        page = kind;
        self.title = title;
        input = [value copy];
        images = [[NSMutableDictionary alloc] init];
        loading = [[NSMutableDictionary alloc] init];
    }
    return self;
}

- (id)initVideo:(NSDictionary *)item {
    if ((self = [self initWithPage:Detail title:@"Video" value:[item objectForKey:@"id"]]))
        video = [item mutableCopy];
    return self;
}

- (void)dealloc {
    search.delegate = nil;
    [input release];
    [query release];
    [token release];
    [video release];
    [items release];
    [images release];
    [loading release];
    [request cancel];
    [request release];
    [playback cancel];
    [playback release];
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
    self.navigationItem.prompt = nil;
}

- (void)load:(TLAction)action value:(NSString *)value {
    [self cancelRequest];
    request = [[TLJob start:action input:value delegate:self] retain];
    self.navigationItem.prompt = @"Loading...";
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = 72;
    if (page == Menu || page == Library) {
        self.tableView.rowHeight = 48;
        [self setItems:page == Menu ? destinations() : [NSArray arrayWithObjects:History, Later, @"Settings", nil]];
    } else if (page == Settings) {
        [self setItems:[NSArray arrayWithObject:@"Force HLS (144p\u2013360p)"]];
    } else if (page == Search) {
        search = [[[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width - 16, 34)] autorelease];
        search.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        search.text = query;
        search.delegate = self;
        search.placeholder = @"Search YouTube";
        self.navigationItem.titleView = search;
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

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    visible = YES;
    if (page == Local) [self setItems:library(input)];
    else if (page == Detail) [self layoutDetail];
    [self loadIfNeeded];
    if (items && page != Local) [self.tableView reloadData];
    if (page == Detail && !poster.image) [self thumbnail:input];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    visible = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self cancelRequest];
    [search resignFirstResponder];
    [popover dismissPopoverAnimated:NO];
    [playback cancel];
    [playback release];
    playback = nil;
    [player stop];
    poster.hidden = NO;
    play.hidden = NO;
    play.enabled = YES;
    [play setTitle:@"Play" forState:UIControlStateNormal];
    [self clearImages];
}

- (void)viewDidUnload {
    [super viewDidUnload];
    [player stop];
    [player release];
    player = nil;
    poster = nil;
    play = nil;
    titleLabel = nil;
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
    if ([self isViewLoaded]) {
        for (UITableViewCell *cell in [self.tableView visibleCells]) cell.imageView.image = nil;
    }
}

- (void)didReceiveMemoryWarning {
    [self clearImages];
    if (!visible || poster.hidden) poster.image = nil;
    if (!visible && (page == Browse || page == Shorts || page == Search || page == Comments)) {
        [self cancelRequest];
        [items release];
        items = nil;
        if ([self isViewLoaded]) [self.tableView reloadData];
    }
    [super didReceiveMemoryWarning];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return pad() || orientation != UIInterfaceOrientationPortraitUpsideDown;
}

- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [query release];
    query = nil;
    [self cancelRequest];
    [self setItems:nil];
    if ([text length] > 1) [self performSelector:@selector(suggest) withObject:nil afterDelay:0.4];
}

- (void)suggest {
    [self load:TLSuggest value:search.text];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)bar {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [bar resignFirstResponder];
    [query release];
    query = [bar.text copy];
    if ([query length]) [self load:TLSearch value:query];
}

- (void)buildDetail {
    UIView *header = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 320)] autorelease];
    player = [[TLPlayer alloc] initWithFrame:CGRectMake(0, 0, 320, 180)];
    player.backgroundColor = [UIColor blackColor];
    player.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:player];
    poster = [[[UIImageView alloc] initWithFrame:player.frame] autorelease];
    poster.contentMode = UIViewContentModeScaleAspectFit;
    [header addSubview:poster];
    [self thumbnail:input];
    play = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    play.frame = CGRectMake(110, 68, 100, 44);
    play.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                             UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [play setTitle:@"Play" forState:UIControlStateNormal];
    [play addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:play];
    titleLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    titleLabel.numberOfLines = 0;
    titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [header addSubview:titleLabel];
    descriptionLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    descriptionLabel.font = [UIFont systemFontOfSize:14];
    descriptionLabel.numberOfLines = 0;
    [header addSubview:descriptionLabel];
    self.tableView.tableHeaderView = header;
    self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:@"Actions" style:UIBarButtonItemStyleBordered target:self action:@selector(actions)] autorelease];
    [self layoutDetail];
}

- (void)layoutDetail {
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    CGFloat height = MIN(width * 9/16, pad() ? 400 : 240);
    if (player.superview == header) player.frame = CGRectMake(0, 0, width, height);
    poster.frame = CGRectMake(0, 0, width, height);
    play.center = CGPointMake(width/2, height/2);
    titleLabel.text = [video objectForKey:@"title"] ?: input;
    descriptionLabel.text = [video objectForKey:@"description"];
    for (UILabel *label in [NSArray arrayWithObjects:titleLabel, descriptionLabel, nil]) {
        height += 10;
        CGSize size = [label.text sizeWithFont:label.font constrainedToSize:CGSizeMake(width-24, 10000) lineBreakMode:UILineBreakModeWordWrap];
        label.frame = CGRectMake(12, height, width-24, size.height);
        height += size.height;
    }
    header.frame = CGRectMake(0, 0, width, height+12);
    self.tableView.tableHeaderView = header;
}

- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)old {
    if (page == Detail) [self layoutDetail];
}

- (void)actions {
    if (pad()) {
        if (!popover) {
            UIViewController *content = [[[UIViewController alloc] init] autorelease];
            content.view.backgroundColor = [UIColor whiteColor];
            NSArray *titles = [NSArray arrayWithObjects:@"Toggle Watch Later", @"Toggle Subscription", @"Stats for Nerds", @"Stop", nil];
            for (NSUInteger i = 0; i < [titles count]; i++) {
                UIButton *button = [UIButton buttonWithType:UIButtonTypeRoundedRect];
                button.tag = i;
                button.frame = CGRectMake(10, 10 + i*46, 220, 40);
                [button setTitle:[titles objectAtIndex:i] forState:UIControlStateNormal];
                [button addTarget:self action:@selector(popoverAction:) forControlEvents:UIControlEventTouchUpInside];
                [content.view addSubview:button];
            }
            popover = [[UIPopoverController alloc] initWithContentViewController:content];
            popover.popoverContentSize = CGSizeMake(240, 200);
        }
        [popover presentPopoverFromBarButtonItem:self.navigationItem.rightBarButtonItem permittedArrowDirections:UIPopoverArrowDirectionAny animated:YES];
        return;
    }
    UIActionSheet *menu = [[[UIActionSheet alloc] initWithTitle:nil delegate:(id)self cancelButtonTitle:@"Cancel" destructiveButtonTitle:nil
                                               otherButtonTitles:@"Toggle Watch Later", @"Toggle Subscription", @"Stats for Nerds", @"Stop", nil] autorelease];
    [menu showFromTabBar:self.tabBarController.tabBar];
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
    else if (index == 3) {
        [playback cancel];
        [playback release];
        playback = nil;
        [player stop];
        [play setTitle:@"Play" forState:UIControlStateNormal];
        poster.hidden = NO;
        play.hidden = NO;
        play.enabled = YES;
    }
}

- (void)start {
    retry = NO;
    [self resolve];
}

- (void)resolve {
    play.enabled = NO;
    [play setTitle:@"Loading..." forState:UIControlStateNormal];
    playback = [[TLJob start:retry ? TLRetryHLS : TLPlay input:input delegate:self] retain];
}

- (void)playbackEnded:(BOOL)error {
    poster.hidden = NO;
    play.hidden = NO;
    if (error && !retry && ![defaults() boolForKey:@"ForceHLS"]) {
        retry = YES;
        [self resolve];
    } else if (error) alert(@"The system player could not open this stream.");
}

- (void)job:(TLJob *)job finished:(id)result {
    if (job.action == TLThumbnail) {
        [loading removeObjectForKey:job.input];
        UIImage *image = result ? [UIImage imageWithData:result] : nil;
        if (page == Detail && [job.input isEqualToString:input]) poster.image = image;
        if ([images count] >= 8) [images removeAllObjects];
        [images setObject:image ?: (id)[NSNull null] forKey:job.input];
        for (UITableViewCell *cell in [self.tableView visibleCells]) {
            NSIndexPath *path = [self.tableView indexPathForCell:cell];
            if (!path || (page == Detail && path.section == 0) || path.row >= [items count]) continue;
            id item = [items objectAtIndex:path.row];
            if (![item isKindOfClass:[NSDictionary class]] || [input isEqualToString:Channels]) continue;
            NSString *key = [item objectForKey:@"id"];
            if ([key isEqual:job.input]) cell.imageView.image = image;
            else [self thumbnail:key];
        }
        return;
    }
    if (job == playback) {
        [playback release];
        playback = nil;
        play.enabled = YES;
        [play setTitle:@"Play" forState:UIControlStateNormal];
        if (!result) alert(@"No compatible 360p MP4 or 144p\u2013360p MPEG-TS stream was found.");
        else if ([player start:result video:input delegate:self]) {
            poster.hidden = YES;
            play.hidden = YES;
            retry = [result variant] != nil;
            save(History, video, NO);
        } else alert(@"Could not start the local player.");
        return;
    }
    if (job != request) return;
    [request release];
    request = nil;
    self.navigationItem.prompt = nil;
    if (page == Detail) {
        for (NSString *key in [NSArray arrayWithObjects:@"title", @"author", @"description", @"channel", nil])
            if ([[result objectForKey:key] length]) [video setObject:[result objectForKey:key] forKey:key];
        [token release];
        token = [[result objectForKey:@"comments"] copy];
        [self layoutDetail];
        [self setItems:[result objectForKey:@"related"]];
    } else {
        [self setItems:result];
        if (![items count] && job.action != TLSuggest)
            self.navigationItem.prompt = page == Comments ? @"No comments available" : @"No videos available";
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    return page == Detail ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return page == Detail && section == 0 ? 1 : [items count];
}

- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    return page == Detail && section == 1 && [items count] ? @"Related videos" : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)path {
    if (page != Comments) return table.rowHeight;
    NSString *text = [items objectAtIndex:path.row];
    return MAX(44, [text sizeWithFont:[UIFont systemFontOfSize:15] constrainedToSize:CGSizeMake(table.bounds.size.width-30, 10000) lineBreakMode:UILineBreakModeWordWrap].height + 20);
}

- (void)thumbnail:(NSString *)key {
    if ((!visible && !pad()) || !key) return;
    if ([loading count] >= 2 || [loading objectForKey:key] || [images objectForKey:key]) return;
    [loading setObject:[TLJob start:TLThumbnail input:key delegate:self] forKey:key];
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"row"];
    if (!cell) cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"row"] autorelease];
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.textLabel.numberOfLines = page == Comments ? 0 : 2;
    cell.detailTextLabel.text = nil;
    cell.imageView.image = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    if (page == Detail && path.section == 0) {
        cell.textLabel.text = [token length] ? @"Comments" : @"Comments unavailable";
        return cell;
    }
    id item = [items objectAtIndex:path.row];
    if ([item isKindOfClass:[NSString class]]) {
        cell.textLabel.text = item;
        if (page == Menu || page == Library) cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (page == Settings) {
            UISwitch *toggle = [[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
            toggle.on = [defaults() boolForKey:@"ForceHLS"];
            [toggle addTarget:self action:@selector(change:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
    } else {
        BOOL channel = [input isEqualToString:Channels];
        cell.textLabel.text = [item objectForKey:channel ? @"author" : @"title"];
        if (!channel) {
            cell.detailTextLabel.text = [item objectForKey:@"author"];
            NSString *key = [item objectForKey:@"id"];
            id image = [images objectForKey:key];
            if (image != [NSNull null]) cell.imageView.image = image;
            [self thumbnail:key];
        }
    }
    return cell;
}

- (void)change:(UISwitch *)toggle {
    [defaults() setBool:toggle.on forKey:@"ForceHLS"];
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (page == Detail && path.section == 0) {
        if ([token length]) [app() open:[[[TLPage alloc] initWithPage:Comments title:@"Comments" value:token] autorelease]];
        return;
    }
    id item = [items objectAtIndex:path.row];
    if (page == Menu) {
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
    [stack pushViewController:page animated:YES];
}

- (void)applicationDidFinishLaunching:(UIApplication *)application {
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
            NSString *icon = [@"Tab" stringByAppendingString:page.title];
            stack.tabBarItem = [[[UITabBarItem alloc] initWithTitle:page.title image:[UIImage imageNamed:icon] tag:i] autorelease];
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
    NSDictionary *item = [NSDictionary dictionaryWithObject:key forKey:@"id"];
    [self open:[[[TLPage alloc] initVideo:item] autorelease]];
    return YES;
}

- (void)dealloc {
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
