#import "Player.h"
#include <math.h>

@interface TLPlayer ()
- (void)update;
- (void)showControls;
- (NSString *)statistics;
@end

static NSString *clockText(double seconds) {
    if (!isfinite(seconds) || seconds < 0 || seconds > 3600000) return @"--:--";
    int value = (int)seconds;
    return [NSString stringWithFormat:@"%d:%02d", value/60, value%60];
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
    slider.frame = CGRectMake(48, 0, MAX(0, width-204), 44);
    timeLabel.frame = CGRectMake(width-152, 0, 108, 44);
    expand.frame = CGRectMake(width-44, 0, 44, 44);
    stats.frame = CGRectMake(8, 8, width-16, 88);
}

- (BOOL)start:(TLStream *)source video:(NSString *)video delegate:(id<TLPlayerDelegate>)target {
    [self stop];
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
    movie = [[MPMoviePlayerController alloc] initWithContentURL:url];
    if (!movie) {
        [self stop];
        return NO;
    }
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(finished:) name:MPMoviePlayerPlaybackDidFinishNotification object:movie];
    inlinePlayer = [movie respondsToSelector:@selector(view)];
    if (inlinePlayer) {
        movie.controlStyle = MPMovieControlStyleNone;
        movie.view.frame = self.bounds;
        movie.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:movie.view];
        UIButton *tap = [UIButton buttonWithType:UIButtonTypeCustom];
        tap.frame = self.bounds;
        tap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [tap addTarget:self action:@selector(toggleControls) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:tap];
        controls = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        controls.backgroundColor = [UIColor colorWithWhite:0 alpha:0.8];
        [self addSubview:controls];
        playButton = [self button:@"II" action:@selector(togglePlay)];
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
        [center addObserver:self selector:@selector(stateChanged) name:MPMoviePlayerPlaybackStateDidChangeNotification object:movie];
        [self setNeedsLayout];
        [self showControls];
    }
    [movie play];
    return YES;
}

- (void)finished:(NSNotification *)note {
    BOOL error = [[[note userInfo] objectForKey:@"MPMoviePlayerPlaybackDidFinishReasonUserInfoKey"] intValue] == MPMovieFinishReasonPlaybackError ||
                 [[note userInfo] objectForKey:@"error"] != nil;
    [self stop];
    [delegate playbackEnded:error];
}

- (void)stateChanged {
    BOOL playing = movie.playbackState == MPMoviePlaybackStatePlaying;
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
    slider.enabled = isfinite(duration) && duration > 0;
    if (!seeking) slider.value = slider.enabled && isfinite(position) ? position/duration : 0;
    timeLabel.text = [NSString stringWithFormat:@"%@ / %@", clockText(position), slider.enabled ? clockText(duration) : @"Live"];
    if (stats) stats.text = [self statistics];
}

- (void)togglePlay {
    if (movie.playbackState == MPMoviePlaybackStatePlaying) [movie pause];
    else [movie play];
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
    controls.hidden = NO;
    if (movie.playbackState == MPMoviePlaybackStatePlaying)
        [self performSelector:@selector(hideControls) withObject:nil afterDelay:3];
}

- (void)toggleControls {
    if (controls.hidden) [self showControls];
    else [self hideControls];
}

- (void)toggleFullscreen {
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
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [timer invalidate];
    timer = nil;
    if (fullscreen) [self toggleFullscreen];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [movie stop];
    [movie release];
    movie = nil;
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
    stats = nil;
    playButton = nil;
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
