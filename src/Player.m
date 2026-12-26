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

// The 3.1 fullscreen player has no public orientation property. Only use its
// optional selector when the system player itself advertises it.
@interface MPMoviePlayerController (TLLegacyOrientation)
- (void)setOrientation:(UIInterfaceOrientation)orientation animated:(BOOL)animated;
@end

@interface TLPlayer ()
- (void)update;
- (void)showControls;
- (NSString *)statistics;
- (void)markReady;
- (void)toggleFullscreen;
- (void)showLoading;
- (void)hideLoading;
@end

typedef enum { PlayIcon, PauseIcon, ExpandIcon, CollapseIcon } ControlIcon;

static UIImage *controlImage(ControlIcon icon) {
    static UIImage *images[4];
    if (images[icon]) return images[icon];
    CGSize size = CGSizeMake(20, 20);
    if ([[UIScreen mainScreen] respondsToSelector:@selector(scale)]) UIGraphicsBeginImageContextWithOptions(size, NO, 0);
    else UIGraphicsBeginImageContext(size);
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetRGBFillColor(context, 1, 1, 1, 1);
    if (icon == PlayIcon) {
        CGContextMoveToPoint(context, 3, 1);
        CGContextAddLineToPoint(context, 18, 10);
        CGContextAddLineToPoint(context, 3, 19);
        CGContextFillPath(context);
    } else if (icon == PauseIcon) {
        CGContextFillRect(context, CGRectMake(3, 2, 5, 16));
        CGContextFillRect(context, CGRectMake(12, 2, 5, 16));
    } else {
        for (int i = 0; i < 4; i++) {
            CGContextSaveGState(context);
            CGContextTranslateCTM(context, i & 1 ? 20 : 0, i & 2 ? 20 : 0);
            CGContextScaleCTM(context, i & 1 ? -1 : 1, i & 2 ? -1 : 1);
            if (icon == CollapseIcon) {
                CGContextTranslateCTM(context, 10, 10);
                CGContextScaleCTM(context, -1, -1);
            }
            CGContextFillRect(context, CGRectMake(1, 1, 7, 2));
            CGContextFillRect(context, CGRectMake(1, 1, 2, 7));
            CGContextRestoreGState(context);
        }
    }
    images[icon] = [UIGraphicsGetImageFromCurrentImageContext() retain];
    UIGraphicsEndImageContext();
    return images[icon];
}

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

- (BOOL)start:(TLStream *)source video:(NSString *)video shortVideo:(BOOL)shortForm delegate:(id<TLPlayerDelegate>)target {
    [self stop];
    started = [NSDate timeIntervalSinceReferenceDate];
    ready = NO;
    [lastStats release];
    lastStats = nil;
    delegate = target;
    shortVideo = shortForm;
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
    TLImportantLog(@"player start video=%@ client=%@ format=%@ inline=%d", videoID, stream.client ?: @"pending", stream.format ?: @"pending", inlinePlayer);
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
        playButton = [self button:nil action:@selector(togglePlay)];
        [playButton setImage:controlImage(PlayIcon) forState:UIControlStateNormal];
        NSInteger seconds = [[NSUserDefaults standardUserDefaults] integerForKey:@"SkipInterval"];
        back = [self button:[NSString stringWithFormat:@"-%ld", (long)seconds] action:@selector(skip:)];
        forward = [self button:[NSString stringWithFormat:@"+%ld", (long)seconds] action:@selector(skip:)];
        back.titleLabel.font = forward.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        back.tag = -seconds;
        forward.tag = seconds;
        back.enabled = forward.enabled = NO;
        expand = [self button:nil action:@selector(toggleFullscreen)];
        [expand setImage:controlImage(ExpandIcon) forState:UIControlStateNormal];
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
        if (!source || [[NSUserDefaults standardUserDefaults] boolForKey:@"StartFullscreen"]) [self toggleFullscreen];
    } else {
        UIInterfaceOrientation orientation = shortVideo ? UIInterfaceOrientationPortrait : UIInterfaceOrientationLandscapeRight;
        [[UIApplication sharedApplication] setStatusBarOrientation:orientation animated:NO];
        if ([movie respondsToSelector:@selector(setOrientation:animated:)])
            [movie setOrientation:orientation animated:NO];
        [center addObserver:self selector:@selector(preloaded:) name:@"MPMoviePlayerContentPreloadDidFinishNotification" object:movie];
    }
    [movie play];
    if ([self usingSystemFullscreen] && !ready) [self showLoading];
    return YES;
}

- (void)loadingTick:(NSTimer *)sender {
    UIApplication *application = [UIApplication sharedApplication];
    UIWindow *window = [application keyWindow];
    for (UIWindow *candidate in application.windows) {
        if (!candidate.hidden && candidate.windowLevel < UIWindowLevelAlert &&
            candidate.windowLevel >= window.windowLevel) window = candidate;
    }
    if (!window || !loadingBar) return;
    UIView *root = window;
    if ([window respondsToSelector:@selector(rootViewController)] && window.rootViewController)
        root = window.rootViewController.view;
    if (loadingBar.superview != root) [root addSubview:loadingBar];
    if ([root.subviews lastObject] != loadingBar) [root bringSubviewToFront:loadingBar];
    CGFloat width = root.bounds.size.width;
    CGFloat inset = 0;
    if (!application.statusBarHidden && root == window) {
        CGRect frame = application.statusBarFrame;
        inset = MIN(frame.size.width, frame.size.height);
    }
    loadingBar.frame = CGRectMake(0, inset, width, 44);
    progressBar.frame = CGRectMake(83, 17, MAX(0, width-98), 10);
    activity.center = CGPointMake(96, 22);
    float value = [delegate loadingProgress];
    progressBar.hidden = value < 0;
    activity.hidden = value >= 0;
    if (value >= 0) progressBar.progress = value;
}

- (void)cancelLoading {
    id<TLPlayerDelegate> target = delegate;
    [self stop];
    [target playbackEnded:TLDismissed];
}

- (void)showLoading {
    if (loadingBar || ready || UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) return;
    loadingBar = [[UIView alloc] initWithFrame:CGRectZero];
    loadingBar.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.9];
    UIButton *done = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    done.frame = CGRectMake(8, 5, 64, 34);
    [done setTitle:@"Done" forState:UIControlStateNormal];
    [done addTarget:self action:@selector(cancelLoading) forControlEvents:UIControlEventTouchUpInside];
    [loadingBar addSubview:done];
    progressBar = [[[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault] autorelease];
    [loadingBar addSubview:progressBar];
    activity = [[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite] autorelease];
    [loadingBar addSubview:activity];
    [activity startAnimating];
    loadingTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(loadingTick:) userInfo:nil repeats:YES];
    [self loadingTick:nil];
}

- (void)hideLoading {
    [loadingTimer invalidate];
    loadingTimer = nil;
    [loadingBar removeFromSuperview];
    [loadingBar release];
    loadingBar = nil;
    activity = nil;
    progressBar = nil;
}

- (BOOL)publish:(TLStream *)source {
    if (!movie || stream || ![proxy publish:source]) return NO;
    stream = [source retain];
    return YES;
}

static NSError *playbackError(NSNotification *note) {
    for (id value in [[note userInfo] allValues])
        if ([value isKindOfClass:[NSError class]]) return value;
    return nil;
}

- (void)markReady {
    if (ready || !movie || !stream) return;
    ready = YES;
    [self hideLoading];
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
    BOOL explicitError = failure || [[note userInfo] objectForKey:@"error"] != nil;
    TLPlaybackOutcome outcome = TLFinishOutcome(reason ? [reason intValue] : -1, explicitError,
                                                ready, [proxy sentMedia], [proxy failed]);
    // Older fullscreen players omit the reason. An unrequested final VOD segment
    // distinguishes an early exit from a natural end even after successful preload.
    if (!reason && outcome == TLCompleted && [proxy endedEarly]) outcome = TLDismissed;
    if (!stream && !reason && !explicitError && ![proxy failed]) outcome = TLDismissed;
    TLImportantLog(@"player finished reason=%d outcome=%@ domain=%@ code=%ld ready=%d elapsed=%ldms proxy=%@",
          reason ? [reason intValue] : -1, outcome == TLCompleted ? @"completed" : outcome == TLDismissed ? @"dismissed" : @"error",
          [failure domain] ?: @"none", (long)[failure code],
          ready, TLMillisSince(started), [proxy statistics]);
    id<TLPlayerDelegate> target = delegate;
    [self stop];
    [target playbackEnded:outcome];
}

- (void)stateChanged:(NSNotification *)note {
    TLLog(@"player state=%ld", (long)movie.playbackState);
    BOOL playing = movie.playbackState == MPMoviePlaybackStatePlaying;
    if (playing) [self markReady];
    [playButton setImage:controlImage(playing ? PauseIcon : PlayIcon) forState:UIControlStateNormal];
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
    UIInterfaceOrientation orientation = shortVideo ? UIInterfaceOrientationPortrait : UIInterfaceOrientationLandscapeRight;
    [[UIApplication sharedApplication] setStatusBarOrientation:orientation animated:NO];
    if ([UIViewController respondsToSelector:@selector(attemptRotationToDeviceOrientation)])
        [UIViewController attemptRotationToDeviceOrientation];
    if (!ready) [self showLoading];
    TLImportantLog(@"player native fullscreen entered short=%d orientation=%d", shortVideo, (int)orientation);
}

- (void)exitedFullscreen:(NSNotification *)note {
    [self hideLoading];
    fullscreen = NO;
    movie.controlStyle = MPMovieControlStyleNone;
    tap.hidden = NO;
    stats.hidden = NO;
    [self showControls];
    TLImportantLog(@"player native fullscreen exited");
    [delegate restorePortrait];
    if (!stream) {
        id<TLPlayerDelegate> target = delegate;
        [self stop];
        [target playbackEnded:TLDismissed];
    }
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
    [expand setImage:controlImage(fullscreen ? CollapseIcon : ExpandIcon) forState:UIControlStateNormal];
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

- (void)clearConnections {
    [proxy clearConnections];
}

- (void)stop {
    BOOL restore = [self usingSystemFullscreen];
    if (movie) TLImportantLog(@"player stop ready=%d proxy=%@", ready, [proxy statistics]);
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [timer invalidate];
    timer = nil;
    [self hideLoading];
    [proxy stop];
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
    if (proxy && stream && !lastStats) lastStats = [[self statistics] copy];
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
    if (restore) [delegate restorePortrait];
    delegate = nil;
}

- (void)dealloc {
    [self stop];
    [lastStats release];
    [super dealloc];
}
@end
