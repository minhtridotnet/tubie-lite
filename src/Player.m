#import "Player.h"
#import "Diagnostics.h"
#include <math.h>

#if __has_include(<AudioToolbox/AudioSession.h>)
#import <AudioToolbox/AudioSession.h>
#else
// Some iOS 5.1 SDK archives omit the header. AudioToolbox still exports these C APIs.
#import <CoreFoundation/CoreFoundation.h>
extern OSStatus AudioSessionInitialize(CFRunLoopRef, CFStringRef, void (*)(void *, UInt32), void *);
extern OSStatus AudioSessionSetProperty(UInt32, UInt32, const void *);
extern OSStatus AudioSessionSetActive(Boolean);
enum {
    kAudioSessionAlreadyInitialized = 'init',
    kAudioSessionProperty_AudioCategory = 'acat',
    kAudioSessionCategory_MediaPlayback = 'medi'
};
#endif

@interface TLPlayer ()
- (void)update;
- (void)showControls;
- (NSString *)statistics;
- (void)markReady;
- (void)toggleFullscreen;
@end

static NSString *clockText(double seconds) {
    if (!isfinite(seconds) || seconds < 0 || seconds > 3600000) return @"--:--";
    int value = (int)seconds;
    return [NSString stringWithFormat:@"%d:%02d", value/60, value%60];
}

static BOOL activateAudio(void) {
    static BOOL initialized = NO;
    if (!initialized) {
        OSStatus result = AudioSessionInitialize(NULL, NULL, NULL, NULL);
        initialized = result == 0 || result == kAudioSessionAlreadyInitialized;
        TLImportantLog(@"audio initialize=%ld", (long)result);
        if (!initialized) return NO;
    }
    UInt32 category = kAudioSessionCategory_MediaPlayback;
    OSStatus configured = AudioSessionSetProperty(kAudioSessionProperty_AudioCategory, sizeof(category), &category);
    OSStatus activated = AudioSessionSetActive(TRUE);
    TLImportantLog(@"audio playback category=%ld active=%ld", (long)configured, (long)activated);
    return activated == 0;
}

@implementation TLPlayer
- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:title forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [controls addSubview:button];
    return button;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    controls.frame = CGRectMake(0, height-44, width, 44);
    playButton.frame = CGRectMake(0, 0, 44, 44);
    back.frame = CGRectMake(44, 0, 44, 44);
    forward.frame = CGRectMake(88, 0, 44, 44);
    CGFloat labelWidth = width < 380 ? 80 : 108;
    slider.frame = CGRectMake(136, 0, MAX(0, width-180-labelWidth), 44);
    timeLabel.frame = CGRectMake(width-40-labelWidth, 0, labelWidth, 44);
    expand.frame = CGRectMake(width-40, 0, 40, 44);
    stats.frame = CGRectMake(8, 8, width-16, 88);
}

- (BOOL)start:(TLStream *)source video:(NSString *)video delegate:(id<TLPlayerDelegate>)target {
    [self stop];
    started = [NSDate timeIntervalSinceReferenceDate];
    ready = NO;
    [lastStats release];
    lastStats = nil;
    delegate = target;
    stream = [source retain];
    videoID = [video copy];
    proxy = [[TLProxy alloc] init];
    NSURL *url = [proxy start:stream];
    if (!url) {
        [self stop];
        return NO;
    }
    audioActive = activateAudio();
    movie = [[MPMoviePlayerController alloc] initWithContentURL:url];
    if (!movie) {
        [self stop];
        return NO;
    }
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(finished:) name:MPMoviePlayerPlaybackDidFinishNotification object:movie];
    inlinePlayer = [movie respondsToSelector:@selector(view)];
    TLImportantLog(@"player start video=%@ client=%@ format=%@ inline=%d", videoID, stream.client, stream.format, inlinePlayer);
    if (inlinePlayer) {
        movie.controlStyle = MPMovieControlStyleNone;
        movie.view.frame = self.bounds;
        movie.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:movie.view];
        tap = [UIButton buttonWithType:UIButtonTypeCustom];
        tap.frame = self.bounds;
        tap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [tap addTarget:self action:@selector(toggleControls) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:tap];
        controls = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        controls.backgroundColor = [UIColor colorWithWhite:0 alpha:0.8];
        [self addSubview:controls];
        playButton = [self button:@"II" action:@selector(togglePlay)];
        NSInteger seconds = [[NSUserDefaults standardUserDefaults] integerForKey:@"SkipInterval"];
        back = [self button:[NSString stringWithFormat:@"-%ld", (long)seconds] action:@selector(skip:)];
        forward = [self button:[NSString stringWithFormat:@"+%ld", (long)seconds] action:@selector(skip:)];
        back.titleLabel.font = forward.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        back.tag = -seconds;
        forward.tag = seconds;
        back.enabled = forward.enabled = NO;
        expand = [self button:@"+" action:@selector(toggleFullscreen)];
        slider = [[[UISlider alloc] initWithFrame:CGRectZero] autorelease];
        [controls addSubview:slider];
        [slider addTarget:self action:@selector(beginSeek) forControlEvents:UIControlEventTouchDown];
        [slider addTarget:self action:@selector(endSeek) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        timeLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        timeLabel.font = [UIFont systemFontOfSize:11];
        timeLabel.textColor = [UIColor whiteColor];
        timeLabel.backgroundColor = [UIColor clearColor];
        timeLabel.textAlignment = UITextAlignmentCenter;
        [controls addSubview:timeLabel];
        [center addObserver:self selector:@selector(stateChanged:) name:MPMoviePlayerPlaybackStateDidChangeNotification object:movie];
        [center addObserver:self selector:@selector(loadChanged:) name:MPMoviePlayerLoadStateDidChangeNotification object:movie];
        if (UI_USER_INTERFACE_IDIOM() != UIUserInterfaceIdiomPad) {
            [center addObserver:self selector:@selector(enteredFullscreen:) name:MPMoviePlayerWillEnterFullscreenNotification object:movie];
            [center addObserver:self selector:@selector(exitedFullscreen:) name:MPMoviePlayerDidExitFullscreenNotification object:movie];
        }
        [self setNeedsLayout];
        [self showControls];
        if ([[NSUserDefaults standardUserDefaults] boolForKey:@"StartFullscreen"]) [self toggleFullscreen];
    } else {
        [center addObserver:self selector:@selector(preloaded:) name:@"MPMoviePlayerContentPreloadDidFinishNotification" object:movie];
    }
    [movie play];
    return YES;
}

static NSError *playbackError(NSNotification *note) {
    for (id value in [[note userInfo] allValues])
        if ([value isKindOfClass:[NSError class]]) return value;
    return nil;
}

- (void)markReady {
    if (ready || !movie) return;
    ready = YES;
    TLImportantLog(@"player ready elapsed=%ldms", TLMillisSince(started));
    [delegate playbackReady];
}

- (void)preloaded:(NSNotification *)note {
    NSError *error = playbackError(note);
    TLImportantLog(@"legacy preload domain=%@ code=%ld", [error domain] ?: @"none", (long)[error code]);
    if (error) [self finished:note];
    else [self markReady];
}

- (void)loadChanged:(NSNotification *)note {
    MPMovieLoadState state = movie.loadState;
    TLLog(@"player load state=%lu", (unsigned long)state);
    if (state & (MPMovieLoadStatePlayable | MPMovieLoadStatePlaythroughOK)) [self markReady];
}

- (void)finished:(NSNotification *)note {
    if (note.object != movie) return;
    NSNumber *reason = [[note userInfo] objectForKey:@"MPMoviePlayerPlaybackDidFinishReasonUserInfoKey"];
    NSError *failure = playbackError(note);
    BOOL dismissed = reason && [reason intValue] == MPMovieFinishReasonUserExited;
    BOOL startupFailed = [proxy failed] || (!ready && !inlinePlayer && !reason && ![proxy sentMedia]);
    BOOL error = !dismissed && (failure || [reason intValue] == MPMovieFinishReasonPlaybackError ||
                 [[note userInfo] objectForKey:@"error"] != nil || startupFailed);
    TLImportantLog(@"player finished reason=%d error=%d domain=%@ code=%ld ready=%d elapsed=%ldms proxy=%@",
          reason ? [reason intValue] : -1, error, [failure domain] ?: @"none", (long)[failure code],
          ready, TLMillisSince(started), [proxy statistics]);
    [self stop];
    [delegate playbackEnded:error];
}

- (void)stateChanged:(NSNotification *)note {
    TLLog(@"player state=%ld", (long)movie.playbackState);
    BOOL playing = movie.playbackState == MPMoviePlaybackStatePlaying;
    if (playing) [self markReady];
    [playButton setTitle:playing ? @"II" : @">" forState:UIControlStateNormal];
    [timer invalidate];
    timer = nil;
    if (playing) timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self update];
    [self showControls];
}

- (void)tick:(NSTimer *)source {
    [self update];
}

- (void)update {
    double duration = movie.duration, position = movie.currentPlaybackTime;
    slider.enabled = isfinite(duration) && duration > 0 && isfinite(position) && position >= 0;
    back.enabled = forward.enabled = slider.enabled;
    if (!seeking) slider.value = slider.enabled && isfinite(position) ? position/duration : 0;
    timeLabel.text = [NSString stringWithFormat:@"%@ / %@", clockText(position), slider.enabled ? clockText(duration) : @"Live"];
    if (stats) stats.text = [self statistics];
}

- (void)togglePlay {
    if (movie.playbackState == MPMoviePlaybackStatePlaying) [movie pause];
    else [movie play];
}

- (void)skip:(UIButton *)button {
    double position = TLSeekTime(movie.currentPlaybackTime, movie.duration, button.tag);
    if (position >= 0) movie.currentPlaybackTime = position;
    [self update];
    [self showControls];
}

- (void)beginSeek {
    seeking = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideControls) object:nil];
}

- (void)endSeek {
    seeking = NO;
    if (slider.enabled) movie.currentPlaybackTime = movie.duration * slider.value;
    [self showControls];
}

- (void)hideControls {
    if (!seeking) controls.hidden = YES;
}

- (void)showControls {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideControls) object:nil];
    if ([self usingSystemFullscreen]) return;
    controls.hidden = NO;
    if (movie.playbackState == MPMoviePlaybackStatePlaying)
        [self performSelector:@selector(hideControls) withObject:nil afterDelay:3];
}

- (void)toggleControls {
    if (controls.hidden) [self showControls];
    else [self hideControls];
}

- (BOOL)usingSystemFullscreen {
    return movie && (!inlinePlayer || (fullscreen && !home));
}

- (void)enteredFullscreen:(NSNotification *)note {
    if (fullscreen) return;
    fullscreen = YES;
    tap.hidden = YES;
    controls.hidden = YES;
    stats.hidden = YES;
    movie.controlStyle = MPMovieControlStyleFullscreen;
    TLImportantLog(@"player native fullscreen entered");
}

- (void)exitedFullscreen:(NSNotification *)note {
    fullscreen = NO;
    movie.controlStyle = MPMovieControlStyleNone;
    tap.hidden = NO;
    stats.hidden = NO;
    [self showControls];
    TLImportantLog(@"player native fullscreen exited");
}

- (void)toggleFullscreen {
    if (UI_USER_INTERFACE_IDIOM() != UIUserInterfaceIdiomPad) {
        [self enteredFullscreen:nil];
        [movie setFullscreen:YES animated:YES];
        return;
    }
    if (!fullscreen) {
        home = self.superview;
        smallFrame = self.frame;
        UIView *root = nil;
        if ([self.window respondsToSelector:@selector(rootViewController)]) root = self.window.rootViewController.view;
        if (!root) root = self.window;
        self.frame = root.bounds;
        [root addSubview:self];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    } else {
        [home addSubview:self];
        self.frame = smallFrame;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        home = nil;
    }
    fullscreen = !fullscreen;
    [expand setTitle:fullscreen ? @"-" : @"+" forState:UIControlStateNormal];
    [self showControls];
}

- (NSString *)statistics {
    if (!stream && !lastStats) return @"Start playback to see stream statistics.";
    return lastStats ?: [NSString stringWithFormat:@"%@\n%@\n%@\n%@", videoID, stream.client, stream.format, [proxy statistics]];
}

- (void)showStats {
    if (!inlinePlayer || !movie) {
        UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Stats for Nerds" message:[self statistics] delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
        [alert show];
        return;
    }
    if (stats) {
        [stats removeFromSuperview];
        stats = nil;
    } else {
        stats = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        stats.numberOfLines = 4;
        stats.font = [UIFont systemFontOfSize:12];
        stats.backgroundColor = [UIColor colorWithWhite:0 alpha:0.8];
        stats.textColor = [UIColor whiteColor];
        stats.text = [self statistics];
        [self addSubview:stats];
        [self setNeedsLayout];
    }
}

- (void)stop {
    if (movie) TLImportantLog(@"player stop ready=%d proxy=%@", ready, [proxy statistics]);
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [timer invalidate];
    timer = nil;
    if (fullscreen && home) [self toggleFullscreen];
    else if (fullscreen) [movie setFullscreen:NO animated:NO];
    fullscreen = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [movie stop];
    [movie release];
    movie = nil;
    if (audioActive) {
        OSStatus result = AudioSessionSetActive(FALSE);
        TLImportantLog(@"audio deactivate=%ld", (long)result);
        audioActive = NO;
    }
    if (proxy) lastStats = [[self statistics] copy];
    [proxy stop];
    [proxy release];
    proxy = nil;
    [stream release];
    stream = nil;
    [videoID release];
    videoID = nil;
    for (UIView *child in self.subviews) [child removeFromSuperview];
    controls = nil;
    tap = nil;
    stats = nil;
    playButton = nil;
    back = forward = nil;
    expand = nil;
    slider = nil;
    timeLabel = nil;
    seeking = NO;
}

- (void)dealloc {
    [self stop];
    [lastStats release];
    [super dealloc];
}
@end
