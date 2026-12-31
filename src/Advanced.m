#import "Advanced.h"
#import "Media.h"
#import "HTTP.h"

@protocol TLAdvancedPanel
- (void)showPanel:(UIViewController *)panel;
- (void)hidePanel:(UIViewController *)panel;
@end

enum { Overview, Uploads, Live, Quality, Repair, PreferRepair, VerifyCertificates, SkipFailures, MusicOnly, AudioOnly, BaselineOnly, AutoAudio };
static const int heights[] = {0, 144, 240, 360, 480, 720};

static NSString *label(int height) {
    return height ? [NSString stringWithFormat:@"%dp", height] : @"Auto";
}

static NSString *clientKey(NSInteger panel) {
    return panel == Live ? @"LiveClients" : @"UploadClients";
}

static NSArray *clientList(NSInteger panel) {
    return TLClientOrder([[NSUserDefaults standardUserDefaults] arrayForKey:clientKey(panel)], panel == Live);
}

@implementation TLAdvanced
- (id)init {
    return [super initWithStyle:UITableViewStyleGrouped];
}

- (void)dealloc {
    [test cancel];
    [test release];
    [clients release];
    [address release];
    [testID release];
    [super dealloc];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (!panel) self.title = @"Advanced";
    if (panel == Uploads || panel == Live) {
        [clients release];
        clients = [clientList(panel) mutableCopy];
        [self.tableView setEditing:YES animated:NO];
    } else if (panel == Repair) {
        [address release];
        address = [[UITextField alloc] initWithFrame:CGRectMake(10, 6, 260, 32)];
        address.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        address.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
        address.placeholder = @"https://example.org/play/%id%";
        address.text = [[NSUserDefaults standardUserDefaults] stringForKey:@"TubeRepairURL"];
        address.autocapitalizationType = UITextAutocapitalizationTypeNone;
        address.autocorrectionType = UITextAutocorrectionTypeNo;
        address.keyboardType = UIKeyboardTypeURL;
        address.clearButtonMode = UITextFieldViewModeWhileEditing;
        address.returnKeyType = UIReturnKeyDone;
        address.delegate = self;
        self.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:
            UIBarButtonSystemItemSave target:self action:@selector(saveAddress)] autorelease];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [(id<TLAdvancedPanel>)[[UIApplication sharedApplication] delegate] showPanel:self];
    [self.tableView reloadData];
}

- (void)viewWillDisappear:(BOOL)animated {
    [test cancel];
    [test release];
    test = nil;
    [address resignFirstResponder];
    [testID resignFirstResponder];
    [super viewWillDisappear:animated];
    [(id<TLAdvancedPanel>)[[UIApplication sharedApplication] delegate] hidePanel:self];
}

- (void)saveAddress {
    NSString *value = [address.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([value length] && !TLTubeRepairURL(value, @"abcdefghijk", TLResolution())) {
        UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Invalid TubeRepair URL"
            message:@"Enter a server URL or a playback template with %id% and optionally %height%."
            delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
        [alert show];
        return;
    }
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    if ([value length]) [settings setObject:value forKey:@"TubeRepairURL"];
    else [settings removeObjectForKey:@"TubeRepairURL"];
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)testServer {
    [testID resignFirstResponder];
    if (test) return;
    NSString *value = [address.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *key = [testID.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!TLTubeRepairURL(value, key, TLResolution())) {
        UIAlertView *prompt = [[[UIAlertView alloc] initWithTitle:@"Test Server"
            message:@"Enter a valid server URL and an 11-character video ID."
            delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
        [prompt show];
        return;
    }
    test = [[TLJob testRepair:value video:key delegate:self] retain];
    [self.tableView reloadData];
}

- (void)job:(TLJob *)job finished:(id)result {
    if (job != test) return;
    NSString *report = job.repairReport ?: @"No response";
    NSString *detail = result ? [result format] : job.playbackFailure ?
        [NSString stringWithUTF8String:TLPairResult(job.playbackFailure)] : @"No compatible media";
    UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Test Server"
        message:[NSString stringWithFormat:@"%@\n%@", report, detail]
        delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
    [test release];
    test = nil;
    [self.tableView reloadData];
    [alert show];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    if (field == testID) [self testServer];
    else [self saveAddress];
    return YES;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    return panel == Quality && TLHardwareTier() ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if (clients) return [clients count];
    if (panel == Quality) {
        if (TLHardwareTier() && section == 0) return 2;
        return TLQualityTier() ? 6 : 4;
    }
    if (panel == Repair) return 3;
    return TLArmv6() ? AutoAudio : AudioOnly;
}

- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)path {
    return panel == Overview && (path.row+1 == AutoAudio || path.row+1 == BaselineOnly) ? 60 : 44;
}

- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    if (clients && panel == Uploads)
        return @"Drag to change the order. Prefer TubeRepair tries the configured server first without changing this list.";
    if (clients) return @"Drag to change the order. The first client has priority.";
    if (panel == Quality) {
        if (TLHardwareTier() && section == 0) return @"HD supports up to 30 fps.";
        return @"A fixed resolution requires an exact match.";
    }
    if (panel == Repair) return @"Used for normal videos. Enter a server URL or a direct MP4 or HLS template with %id% and optional %height%. HTTPS is preferred. HTTP is used only when entered explicitly. Clear and save to disable.";
    NSString *help = @"Keep Verify Certificates on unless the device clock or certificate bundle prevents connections. Turning it off lets other parties impersonate servers.\n\nMusic Only checks YouTube categories as results load. Audio Only skips video. Skip failed streams remembers the video, client and rendition until the next launch.";
    if (TLArmv6()) return [@"Skip Main and High Profiles requires H.264 Baseline for all video sources. Audio Only remains available.\n\n" stringByAppendingString:help];
    return help;
}

static NSString *settingsKey(NSInteger row) {
    if (row == PreferRepair) return @"PreferTubeRepair";
    if (row == BaselineOnly) return @"BaselineOnly";
    if (row == AutoAudio) return @"AutoAudio";
    if (row == AudioOnly) return @"AudioOnly";
    if (row == MusicOnly) return @"MusicOnly";
    return @"SkipFailedStreams";
}

- (void)changeSetting:(UISwitch *)sender {
    if (sender.tag == VerifyCertificates) [TLHTTP setVerifyCertificates:sender.on];
    else [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:settingsKey(sender.tag)];
    if (sender.tag == AudioOnly) [self.tableView reloadData];
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                                  reuseIdentifier:nil] autorelease];
    cell.textLabel.font = [UIFont boldSystemFontOfSize:17];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:14];
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    if (clients) {
        cell.textLabel.text = [clients objectAtIndex:path.row];
        cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
        cell.showsReorderControl = YES;
    } else if (panel == Quality) {
        if (TLHardwareTier() && path.section == 0) {
            cell.textLabel.text = path.row ? @"HD" : @"Standard";
            cell.detailTextLabel.text = path.row ? @"144p\u2013720p" : @"144p\u2013360p";
            if ((TLQualityTier() != TLStandard) == (path.row != 0))
                cell.accessoryType = UITableViewCellAccessoryCheckmark;
        } else {
            cell.textLabel.text = label(heights[path.row]);
            if (heights[path.row] == TLResolution()) cell.accessoryType = UITableViewCellAccessoryCheckmark;
        }
    } else if (panel == Repair && path.row == 1) {
        if (!testID) {
            testID = [[UITextField alloc] initWithFrame:CGRectZero];
            testID.placeholder = @"Video ID for testing";
            testID.autocapitalizationType = UITextAutocapitalizationTypeNone;
            testID.autocorrectionType = UITextAutocorrectionTypeNo;
            testID.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            testID.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
            testID.delegate = self;
            testID.returnKeyType = UIReturnKeyDone;
        }
        testID.frame = CGRectMake(10, 6, cell.contentView.bounds.size.width-20, 32);
        [cell.contentView addSubview:testID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (panel == Repair && path.row == 2) {
        cell.textLabel.text = test ? @"Testing..." : @"Test Server";
        cell.textLabel.textColor = [UIColor blueColor];
    } else if (panel == Repair) {
        address.frame = CGRectMake(10, 6, cell.contentView.bounds.size.width-20, 32);
        [cell.contentView addSubview:address];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        NSInteger row = path.row + 1;
        NSArray *titles = [NSArray arrayWithObjects:@"Normal videos", @"Live streams", @"Resolution",
                           @"TubeRepair URL", @"Prefer TubeRepair", @"Verify Certificates", @"Skip failed streams",
                           @"Music Only", @"Audio Only", @"Skip Main and High Profiles",
                           @"Automatically play audio after video failure", nil];
        cell.textLabel.text = [titles objectAtIndex:path.row];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (row == Uploads || row == Live) cell.detailTextLabel.text = [clientList(row) objectAtIndex:0];
        if (row == Quality) cell.detailTextLabel.text = TLResolution() ? label(TLResolution()) :
            TLQualityTier() ? @"HD \u00b7 Auto" : @"Standard \u00b7 Auto";
        if (row == Repair) cell.detailTextLabel.text = [[settings stringForKey:@"TubeRepairURL"] length] ? @"Set" : @"Off";
        if (row >= PreferRepair) {
            cell.accessoryType = UITableViewCellAccessoryNone;
            if (row == AutoAudio || row == BaselineOnly || row == PreferRepair) {
                cell.textLabel.numberOfLines = 2;
                cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
            }
            UISwitch *toggle = [[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
            toggle.tag = row;
            toggle.on = row == VerifyCertificates ? [TLHTTP verifyCertificates] : [settings boolForKey:settingsKey(row)];
            if (row == AutoAudio && [settings boolForKey:@"AudioOnly"]) {
                toggle.enabled = NO;
                cell.textLabel.textColor = [UIColor grayColor];
            }
            [toggle addTarget:self action:@selector(changeSetting:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (panel == Quality) {
        if (TLHardwareTier() && path.section == 0) {
            NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
            [settings setBool:path.row != 0 forKey:@"HDPlayback"];
            if (!path.row && [settings integerForKey:@"Resolution"] > 360) [settings removeObjectForKey:@"Resolution"];
            [table reloadData];
            return;
        }
        [[NSUserDefaults standardUserDefaults] setInteger:heights[path.row] forKey:@"Resolution"];
        [self.navigationController popViewControllerAnimated:YES];
    } else if (panel == Repair && path.row == 2 && !test) {
        [address resignFirstResponder];
        [self testServer];
    } else if (panel == Overview && path.row + 1 < PreferRepair) {
        TLAdvanced *next = [[[TLAdvanced alloc] init] autorelease];
        next->panel = path.row + 1;
        next.title = [table cellForRowAtIndexPath:path].textLabel.text;
        [self.navigationController pushViewController:next animated:YES];
    }
}

- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return clients != nil;
}

- (BOOL)tableView:(UITableView *)table canMoveRowAtIndexPath:(NSIndexPath *)path {
    return clients != nil;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path {
    return NO;
}

- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)source toIndexPath:(NSIndexPath *)destination {
    NSString *name = [clients objectAtIndex:source.row];
    [clients removeObjectAtIndex:source.row];
    [clients insertObject:name atIndex:destination.row];
    [[NSUserDefaults standardUserDefaults] setObject:clients forKey:clientKey(panel)];
}
@end
