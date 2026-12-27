#import "Player.h"
#import "Diagnostics.h"
#include <math.h>
#include <dlfcn.h>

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
- (void)stateChanged:(NSNotification *)note;
- (void)toggleFullscreen;
- (void)setCustomFullscreen:(BOOL)enter animated:(BOOL)animated;
- (void)toggleControls;
- (void)skipSeconds:(int)seconds;
- (BOOL)stackingJump:(int)direction;
- (void)checkPosition;
- (void)hideJump;
- (void)pinchScale:(CGFloat)scale;
@end

// A touch surface also works on iPhone OS 3.1, before gesture recognizers.
@interface TLPlayerSurface : UIView {
    CGPoint origin;
    CGFloat initialDistance, lastDistance;
    BOOL multiple, moved, nativeTap;
    NSTimeInterval touchStart;
}
@end

@implementation TLPlayerSurface
- (id)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        // UIKit 3.1 can expose internal gesture classes without the public tap API.
        if (![MPMoviePlayerController instancesRespondToSelector:@selector(view)]) return self;
        Class tapClass = NSClassFromString(@"UITapGestureRecognizer");
        if (tapClass && [self respondsToSelector:@selector(addGestureRecognizer:)] &&
            [tapClass instancesRespondToSelector:@selector(initWithTarget:action:)] &&
            [tapClass instancesRespondToSelector:@selector(setNumberOfTouchesRequired:)]) {
            UITapGestureRecognizer *gesture = [[tapClass alloc] initWithTarget:self action:@selector(twoFingerTap:)];
            gesture.numberOfTouchesRequired = 2;
            [self addGestureRecognizer:gesture];
            [gesture release];
            nativeTap = YES;
        }
    }
    return self;
}

- (void)twoFingerTap:(id)gesture {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    multiple = YES;
    initialDistance = 0;
    [(TLPlayer *)self.superview togglePlay];
}

- (CGFloat)distance:(UIEvent *)event {
    NSArray *touches = [[event touchesForView:self] allObjects];
    if ([touches count] != 2) return 0;
    CGPoint a = [[touches objectAtIndex:0] locationInView:self];
    CGPoint b = [[touches objectAtIndex:1] locationInView:self];
    return hypotf(a.x-b.x, a.y-b.y);
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if ([[event touchesForView:self] count] > 1) {
        multiple = YES;
        if ([[event touchesForView:self] count] != 2) moved = YES;
        if ([touches count] == 2) touchStart = [[touches anyObject] timestamp];
        initialDistance = lastDistance = [self distance:event];
    } else {
        multiple = moved = NO;
        touchStart = [[touches anyObject] timestamp];
        origin = [[touches anyObject] locationInView:self];
    }
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if (multiple) {
        CGFloat distance = [self distance:event];
        if (distance > 0) lastDistance = distance;
        for (UITouch *touch in touches) {
            CGPoint a = [touch locationInView:self], b = [touch previousLocationInView:self];
            if (hypotf(a.x-b.x, a.y-b.y) > 18 || fabsf(lastDistance-initialDistance) > 18) moved = YES;
        }
        return;
    }
    CGPoint point = [[touches anyObject] locationInView:self];
    if (hypotf(point.x-origin.x, point.y-origin.y) > 12) moved = YES;
}

- (void)singleTap {
    [(TLPlayer *)self.superview toggleControls];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    TLPlayer *player = (TLPlayer *)self.superview;
    if (multiple) {
        CGFloat distance = [self distance:event];
        if (distance > 0) lastDistance = distance;
        if (initialDistance > 0) {
            CGFloat scale = lastDistance/initialDistance;
            if (scale >= 1.18 || scale <= 0.85) [player pinchScale:scale];
            else if (!nativeTap && !moved && fabsf(lastDistance-initialDistance) < 18 &&
                     [[touches anyObject] timestamp]-touchStart <= 0.45) [player togglePlay];
        }
        initialDistance = 0;
        return;
    }
    if (moved) return;
    UITouch *touch = [touches anyObject];
    int direction = origin.x < self.bounds.size.width/2 ? -1 : 1;
    if (touch.tapCount == 2 || [player stackingJump:direction]) {
        int interval = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"SkipInterval"];
        if (interval <= 0) interval = 10;
        [player skipSeconds:direction * interval];
    } else if (touch.tapCount == 1) {
        [self performSelector:@selector(singleTap) withObject:nil afterDelay:0.3];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    initialDistance = 0;
    moved = YES;
}

- (void)willMoveToSuperview:(UIView *)parent {
    if (!parent) [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [super willMoveToSuperview:parent];
}
@end

UIImage *TLPlaybackIcon(TLControlIcon icon) {
    static UIImage *images[TLReplayIcon+1];
    if (images[icon]) return images[icon];
    CGSize size = CGSizeMake(20, 20);
    if ([[UIScreen mainScreen] respondsToSelector:@selector(scale)]) UIGraphicsBeginImageContextWithOptions(size, NO, 0);
    else UIGraphicsBeginImageContext(size);
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetRGBFillColor(context, 1, 1, 1, 1);
    if (icon == TLPlayIcon) {
        CGContextMoveToPoint(context, 3, 1);
        CGContextAddLineToPoint(context, 18, 10);
        CGContextAddLineToPoint(context, 3, 19);
        CGContextFillPath(context);
    } else if (icon == TLPauseIcon) {
        CGContextFillRect(context, CGRectMake(3, 2, 5, 16));
        CGContextFillRect(context, CGRectMake(12, 2, 5, 16));
    } else if (icon == TLReplayIcon) {
        CGContextSetRGBStrokeColor(context, 1, 1, 1, 1);
        CGContextSetLineWidth(context, 2);
        CGContextAddArc(context, 10, 10, 7, -M_PI_2, M_PI*0.8, 0);
        CGContextStrokePath(context);
        CGContextMoveToPoint(context, 10, 0);
        CGContextAddLineToPoint(context, 10, 6);
        CGContextAddLineToPoint(context, 5, 3);
        CGContextFillPath(context);
    } else if (icon == TLCloseIcon) {
        CGContextSetRGBStrokeColor(context, 1, 1, 1, 1);
        CGContextSetLineWidth(context, 2.5);
        CGContextSetLineCap(context, kCGLineCapRound);
        CGContextMoveToPoint(context, 5, 5);
        CGContextAddLineToPoint(context, 15, 15);
        CGContextMoveToPoint(context, 15, 5);
        CGContextAddLineToPoint(context, 5, 15);
        CGContextStrokePath(context);
    } else {
        for (int i = 0; i < 4; i++) {
            CGContextSaveGState(context);
            CGContextTranslateCTM(context, i & 1 ? 20 : 0, i & 2 ? 20 : 0);
            CGContextScaleCTM(context, i & 1 ? -1 : 1, i & 2 ? -1 : 1);
            if (icon == TLCollapseIcon) {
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

BOOL TLBackgroundSupported(void) {
    UIDevice *device = [UIDevice currentDevice];
    return [device.systemVersion intValue] >= 4 &&
           [device respondsToSelector:@selector(isMultitaskingSupported)] && [device isMultitaskingSupported];
}

BOOL TLBackgroundEnabled(void) {
    return TLBackgroundSupported() && [[NSUserDefaults standardUserDefaults] boolForKey:@"BackgroundPlayback"];
}

// Resolve iOS 5 symbols only after the system exposes the Now Playing center.
static NSString *mediaKey(const char *name) {
    NSString **key = dlsym(RTLD_DEFAULT, name);
    return key ? *key : nil;
}

static id nowPlayingCenter(void) {
    Class center = NSClassFromString(@"MPNowPlayingInfoCenter");
    return [center respondsToSelector:@selector(defaultCenter)] ? [center performSelector:@selector(defaultCenter)] : nil;
}

@implementation TLPlayer
- (void)publishPlayback {
    if (!stream || !delegate || !TLBackgroundSupported()) return;
    id center = nowPlayingCenter();
    if (!center) return;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    NSString *title = [delegate videoTitle], *channel = [delegate videoChannel];
    if ([title length]) [info setObject:title forKey:MPMediaItemPropertyTitle];
    if ([channel length]) [info setObject:channel forKey:MPMediaItemPropertyArtist];
    UIImage *image = [delegate videoThumbnail];
    if (publishedImage != image) {
        [publishedImage release];
        publishedImage = [image retain];
        [artwork release];
        artwork = image ? [[MPMediaItemArtwork alloc] initWithImage:image] : nil;
    }
    if (artwork) [info setObject:artwork forKey:MPMediaItemPropertyArtwork];
    double total = listening ? listening.duration : movie.duration;
    if (!isfinite(total) || total <= 0) total = stream.seconds;
    if (isfinite(total) && total > 0 && ![stream.duration isEqualToString:@"Live"])
        [info setObject:[NSNumber numberWithDouble:total] forKey:MPMediaItemPropertyPlaybackDuration];
    NSString *elapsed = mediaKey("MPNowPlayingInfoPropertyElapsedPlaybackTime");
    NSString *rate = mediaKey("MPNowPlayingInfoPropertyPlaybackRate");
    double time = audioMovie ? audioMovie.currentPlaybackTime : [self playbackPosition];
    if (elapsed && isfinite(time) && time >= 0) [info setObject:[NSNumber numberWithDouble:time] forKey:elapsed];
    if (rate) [info setObject:[NSNumber numberWithDouble:wantsPlayback ? 1 : 0] forKey:rate];
    [center performSelector:@selector(setNowPlayingInfo:) withObject:info];
}

- (void)clearPlaybackInfo {
    if (stream) [nowPlayingCenter() performSelector:@selector(setNowPlayingInfo:) withObject:nil];
    [publishedImage release];
    publishedImage = nil;
    [artwork release];
    artwork = nil;
}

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
    CGFloat labelWidth = 80;
    jumpLabel.center = CGPointMake(width/2, height/2);
    CGFloat extra = listening ? 0 : 40;
    slider.frame = CGRectMake(44, 0, MAX(0, width-48-extra-labelWidth), 44);
    timeLabel.frame = CGRectMake(width-extra-labelWidth, 0, labelWidth, 44);
    expand.frame = CGRectMake(width-40, 0, 40, 44);
    stats.frame = CGRectMake(8, 8, width-16, 94);
}

- (void)buildControls {
    tap = [[[TLPlayerSurface alloc] initWithFrame:self.bounds] autorelease];
    tap.multipleTouchEnabled = YES;
    tap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:tap];
    controls = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    controls.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    [self addSubview:controls];
    playButton = [self button:nil action:@selector(togglePlay)];
    [playButton setImage:TLPlaybackIcon(TLPlayIcon) forState:UIControlStateNormal];
    jumpLabel = [[[UILabel alloc] initWithFrame:CGRectMake(0, 0, 64, 36)] autorelease];
    jumpLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    jumpLabel.textAlignment = UITextAlignmentCenter;
    jumpLabel.font = [UIFont boldSystemFontOfSize:17];
    jumpLabel.textColor = [UIColor whiteColor];
    jumpLabel.alpha = 0;
    [self addSubview:jumpLabel];
    if (!listening) {
        expand = [self button:nil action:@selector(toggleFullscreen)];
        [expand setImage:TLPlaybackIcon(TLExpandIcon) forState:UIControlStateNormal];
    }
    slider = [[[UISlider alloc] initWithFrame:CGRectZero] autorelease];
    [controls addSubview:slider];
    [slider addTarget:self action:@selector(beginSeek) forControlEvents:UIControlEventTouchDown];
    [slider addTarget:self action:@selector(endSeek) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [slider addTarget:self action:@selector(cancelSeek) forControlEvents:UIControlEventTouchCancel];
    timeLabel = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    timeLabel.font = [UIFont systemFontOfSize:11];
    timeLabel.textColor = [UIColor whiteColor];
    timeLabel.backgroundColor = [UIColor clearColor];
    timeLabel.textAlignment = UITextAlignmentCenter;
    [controls addSubview:timeLabel];
    [self setNeedsLayout];
}

- (void)prepare:(TLStream *)source video:(NSString *)video delegate:(id<TLPlayerDelegate>)target {
    [self stop];
    started = [NSDate timeIntervalSinceReferenceDate];
    ready = NO;
    lastPosition = 0;
    pendingPosition = -1;
    recheckedPosition = NO;
    jumpDirection = 0;
    [lastStats release];
    lastStats = nil;
    if (![video isEqualToString:videoID]) {
        [lastError release];
        lastError = nil;
    }
    delegate = target;
    stream = [source retain];
    [videoID release];
    videoID = [video copy];
    audioActive = activateAudio();
}

- (void)discardCache {
    [cache cancel];
    [cache release];
    cache = nil;
}

- (BOOL)cachedAudio {
    return [cache complete];
}

- (double)playbackPosition {
    if (movie && pendingPosition >= 0) return pendingPosition;
    double time = listening ? listening.position : movie.currentPlaybackTime;
    return isfinite(time) && time > 0 ? time : 0;
}

- (double)lastAudioPosition {
    return lastPosition;
}

- (BOOL)wasAudioPaused {
    return lastAudioPaused;
}

- (void)updateIdleTimer {
    UIApplication *application = [UIApplication sharedApplication];
    BOOL awake = listening && wantsPlayback && !suspended;
    if (awake && !idleChanged) {
        oldIdle = application.idleTimerDisabled;
        application.idleTimerDisabled = YES;
        idleChanged = YES;
    } else if (!awake && idleChanged) {
        application.idleTimerDisabled = oldIdle;
        idleChanged = NO;
    }
}

- (BOOL)audioOnly {
    return listening != nil;
}

- (void)setAudioImage:(UIImage *)image {
    audioArt.image = image;
}

- (BOOL)startAudio:(TLStream *)source video:(NSString *)video image:(UIImage *)image position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target {
    if (!source.videoList && !source.audioList && !source.directAudio) return NO;
    [self prepare:source video:video delegate:target];
    if (!audioActive) {
        [self stop];
        return NO;
    }
    inlinePlayer = YES;
    wantsPlayback = !paused;
    lastPosition = seconds;
    lastAudioPaused = paused;
    if (![cache reusable]) [self discardCache];
    if (!cache) cache = [[TLAudioCache alloc] initWithStream:source position:seconds];
    listening = [[TLListening alloc] initWithStream:source position:seconds cache:cache delegate:self];
    audioArt = [[[UIImageView alloc] initWithFrame:self.bounds] autorelease];
    audioArt.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    audioArt.contentMode = [target isShort] ? UIViewContentModeScaleAspectFit : UIViewContentModeScaleAspectFill;
    audioArt.clipsToBounds = YES;
    audioArt.image = image;
    [self addSubview:audioArt];
    TLLog(@"Audio setup: building controls");
    [self buildControls];
    TLLog(@"Audio setup: updating player state");
    [self stateChanged:nil];
    [listening startPaused:paused];
    TLImportantLog(@"audio only video=%@ client=%@ separate=%d", video, source.client, source.audioList != nil);
    return YES;
}

- (void)audioBufferChanged:(TLListening *)source {
    if (source == listening && !suspended) [delegate playbackStateChanged];
}

- (void)audioReady:(TLListening *)source {
    if (source != listening || suspended) return;
    [self markReady];
    [self stateChanged:nil];
}

- (void)audioEnded:(TLListening *)source {
    if (source != listening) return;
    OSStatus status = source.error;
    if (status) {
        lastAudioPaused = !wantsPlayback;
        lastPosition = MAX(lastPosition, source.position);
        [lastError release];
        lastError = [[NSString alloc] initWithFormat:@"Audio %ld", (long)status];
    }
    TLImportantLog(@"audio only ended code=%ld", (long)status);
    if (status == TLStorageFailed && cache) {
        [self discardCache];
        [self seek:lastPosition];
        return;
    }
    if (!status && suspended && wantsPlayback && TLBackgroundEnabled() && [delegate loopEnabled]) {
        [self seek:0];
        [self publishPlayback];
        TLImportantLog(@"Background Audio Only loop");
        return;
    }
    id<TLPlayerDelegate> target = delegate;
    [self stop];
    [target playbackEnded:status ? TLAudioError : TLCompleted];
}

- (BOOL)start:(TLStream *)source video:(NSString *)video position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target {
    [self discardCache];
    [self prepare:source video:video delegate:target];
    proxy = [[TLProxy alloc] init];
    BOOL legacyPlayer = ![MPMoviePlayerController instancesRespondToSelector:@selector(view)];
    NSURL *url = [proxy start:stream bufferSegments:legacyPlayer];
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
    TLImportantLog(@"player start video=%@ client=%@ format=%@ inline=%d", videoID, stream.client, stream.format, inlinePlayer);
    if (inlinePlayer) {
        wantsPlayback = !paused;
        if (seconds > 0 && ![stream.duration isEqualToString:@"Live"]) {
            pendingPosition = lastPosition = seconds;
            movie.initialPlaybackTime = seconds;
            TLLog(@"Video handoff requested=%.2f paused=%d", seconds, paused);
        }
        if (paused) movie.shouldAutoplay = NO;
        customFullscreen = [[NSUserDefaults standardUserDefaults] boolForKey:@"CustomFullscreen"];
        if (TLBackgroundSupported() && [movie respondsToSelector:@selector(setUseApplicationAudioSession:)])
            movie.useApplicationAudioSession = YES;
        movie.controlStyle = MPMovieControlStyleNone;
        movie.view.frame = self.bounds;
        movie.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:movie.view];
        [self buildControls];
        [center addObserver:self selector:@selector(stateChanged:) name:MPMoviePlayerPlaybackStateDidChangeNotification object:movie];
        [center addObserver:self selector:@selector(loadChanged:) name:MPMoviePlayerLoadStateDidChangeNotification object:movie];
        if (!customFullscreen) {
            [center addObserver:self selector:@selector(enteredFullscreen:) name:MPMoviePlayerWillEnterFullscreenNotification object:movie];
            [center addObserver:self selector:@selector(exitedFullscreen:) name:MPMoviePlayerDidExitFullscreenNotification object:movie];
        }
        [self setNeedsLayout];
        [self showControls];
        if (!paused && seconds <= 0 && [delegate allowFullscreen] && [[NSUserDefaults standardUserDefaults] boolForKey:@"StartFullscreen"]) [self toggleFullscreen];
    } else {
        [center addObserver:self selector:@selector(preloaded:) name:@"MPMoviePlayerContentPreloadDidFinishNotification" object:movie];
    }
    if (paused && inlinePlayer) [movie prepareToPlay];
    else [movie play];
    return YES;
}

static NSError *playbackError(NSNotification *note) {
    for (id value in [[note userInfo] allValues])
        if ([value isKindOfClass:[NSError class]]) return value;
    return nil;
}

- (void)markReady {
    if (ready || (!movie && !listening) || suspended) return;
    ready = YES;
    TLImportantLog(@"player ready elapsed=%ldms", TLMillisSince(started));
    [delegate playbackReady];
    if (movie && pendingPosition >= 0) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
        [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.25];
    }
}

- (void)preloaded:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(preloaded:) withObject:note waitUntilDone:NO];
        return;
    }
    if (!movie || note.object != movie) return;
    NSError *error = playbackError(note);
    TLImportantLog(@"legacy preload domain=%@ code=%ld", [error domain] ?: @"none", (long)[error code]);
    if (error) [self finished:note];
    else [self markReady];
}

- (void)loadChanged:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(loadChanged:) withObject:note waitUntilDone:NO];
        return;
    }
    if (!movie || note.object != movie || suspended) return;
    MPMovieLoadState state = movie.loadState;
    TLLog(@"player load state=%lu", (unsigned long)state);
    buffering = (state & MPMovieLoadStateStalled) != 0;
    if (!buffering && (state & (MPMovieLoadStatePlayable | MPMovieLoadStatePlaythroughOK))) [self markReady];
    [delegate playbackStateChanged];
}

- (void)finished:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(finished:) withObject:note waitUntilDone:NO];
        return;
    }
    if (!movie || note.object != movie || suspended) return;
    NSDictionary *info = [note userInfo];
    NSNumber *reason = [info objectForKey:@"MPMoviePlayerPlaybackDidFinishReasonUserInfoKey"];
    NSError *failure = playbackError(note);
    id rawError = [info objectForKey:@"error"];
    BOOL explicitError = failure || rawError != nil;
    TLPlaybackOutcome outcome = TLFinishOutcome(reason ? [reason intValue] : -1, explicitError,
                                                ready, [proxy sentMedia], [proxy failed]);
    if ((outcome == TLPlaybackError || outcome == TLCompleted) && [proxy failed]) outcome = TLNetworkError;
    if (!reason && !explicitError && inlinePlayer && ready && ![proxy failed] &&
        lastPosition > 0 && movie.playbackState == MPMoviePlaybackStateStopped)
        outcome = TLCompleted;
    if (inlinePlayer && outcome == TLPreloadExit)
        outcome = [proxy sentMedia] ? TLDismissed : TLNetworkError;
    NSString *reported = @"No code reported";
    if (failure) reported = [NSString stringWithFormat:@"%@ %ld", [failure domain], (long)[failure code]];
    else if ([rawError isKindOfClass:[NSNumber class]]) reported = [rawError stringValue];
    if (explicitError) {
        [lastError release];
        lastError = [reported copy];
    }
    TLLog(@"player finish notification=%@ keys=%@ reason=%@ error=%@", note.name,
          [[info allKeys] componentsJoinedByString:@","], reason ?: @"missing", reported);
    // Older fullscreen players omit the reason. An unrequested final VOD segment
    // distinguishes an early exit from a natural end even after successful preload.
    if (outcome == TLCompleted && [proxy endedEarly]) {
        double total = inlinePlayer ? movie.duration : stream.seconds;
        if (!isfinite(total) || total <= 0) total = stream.seconds;
        TLLog(@"Final segment missing position=%.2f duration=%.2f", lastPosition, total);
        if (!reason && (!inlinePlayer || total <= 0 || lastPosition < total-1)) outcome = TLDismissed;
        else if (inlinePlayer && total > 0 && lastPosition > 0 && lastPosition < total-1) outcome = TLNetworkError;
    }
    NSString *status = @"error";
    if (outcome == TLCompleted) status = @"completed";
    else if (outcome == TLDismissed) status = @"dismissed";
    else if (outcome == TLPreloadExit) status = @"preload-exit";
    TLImportantLog(@"player finished reason=%d outcome=%@ error=%@ ready=%d elapsed=%ldms proxy=%@",
          reason ? [reason intValue] : -1, status, reported,
          ready, TLMillisSince(started), [proxy statistics]);
    id<TLPlayerDelegate> target = delegate;
    [self stop];
    [target playbackEnded:outcome];
}

- (void)stateChanged:(NSNotification *)note {
    if (note && ![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(stateChanged:) withObject:note waitUntilDone:NO];
        return;
    }
    if ((!movie && !listening) || suspended || (note && note.object != movie)) return;
    TLLog(@"player state=%ld", movie ? (long)movie.playbackState : (long)wantsPlayback);
    if (movie && ready && wantsPlayback && pendingPosition < 0 && movie.playbackState == MPMoviePlaybackStateStopped) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkStopped:) object:movie];
        [self performSelector:@selector(checkStopped:) withObject:movie afterDelay:0.5];
    }
    BOOL playing = listening ? wantsPlayback : movie.playbackState == MPMoviePlaybackStatePlaying;
    if (playing && !listening) {
        buffering = NO;
        wantsPlayback = YES;
        [self markReady];
    } else if (movie && movie.playbackState == MPMoviePlaybackStatePaused && note) wantsPlayback = NO;
    else if (movie && movie.playbackState == MPMoviePlaybackStateInterrupted) buffering = YES;
    [self updateIdleTimer];
    [delegate playbackStateChanged];
    [playButton setImage:TLPlaybackIcon(playing ? TLPauseIcon : TLPlayIcon) forState:UIControlStateNormal];
    [timer invalidate];
    timer = nil;
    if (playing && self.window)
        timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self update];
    if (!suppressControls) [self showControls];
}

- (void)checkStopped:(MPMoviePlayerController *)source {
    if (!movie || source != movie || suspended || !wantsPlayback || movie.playbackState != MPMoviePlaybackStateStopped) return;
    TLImportantLog(@"player stopped without finish notification position=%.2f", lastPosition);
    [self finished:[NSNotification notificationWithName:MPMoviePlayerPlaybackDidFinishNotification object:source]];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if ((!movie && !listening) || !inlinePlayer || suspended || fullscreen) return;
    if (!self.window) {
        [timer invalidate];
        timer = nil;
    } else if (wantsPlayback && !timer) {
        [self stateChanged:nil];
    }
}

- (void)tick:(NSTimer *)source {
    if (movie && ready && wantsPlayback && pendingPosition < 0 && movie.playbackState == MPMoviePlaybackStateStopped) {
        [self stateChanged:nil];
        return;
    }
    [self update];
}

- (void)update {
    double duration = listening ? listening.duration : movie.duration;
    double position = [self playbackPosition];
    if (!listening && pendingPosition >= 0 && duration <= 0) duration = stream.seconds;
    if (listening && duration <= 0 && stream.seconds > 0 && ![stream.duration isEqualToString:@"Live"])
        duration = stream.seconds;
    if (isfinite(position) && position > 0) lastPosition = position;
    slider.enabled = isfinite(duration) && duration > 0 && isfinite(position) && position >= 0;
    if (!seeking) slider.value = slider.enabled && isfinite(position) ? position/duration : 0;
    timeLabel.text = [NSString stringWithFormat:@"%@ / %@", clockText(position), slider.enabled ? clockText(duration) : @"Live"];
    if (stats) stats.text = [self statistics];
}

- (void)togglePlay {
    if (!movie && !listening) return;
    suppressControls = NO;
    if (suspended) {
        if (!TLBackgroundEnabled() || (!listening && !audioMovie)) return;
        wantsPlayback = !wantsPlayback;
        if (listening) [listening setPaused:!wantsPlayback];
        else if (wantsPlayback) [audioMovie play];
        else [audioMovie pause];
        [self publishPlayback];
        return;
    }
    wantsPlayback = !wantsPlayback;
    if (listening) {
        [listening setPaused:!wantsPlayback];
        [self stateChanged:nil];
        return;
    }
    if (!wantsPlayback) [movie pause];
    else [movie play];
    [delegate playbackStateChanged];
}

- (void)seek:(double)seconds {
    if (!listening) {
        pendingPosition = lastPosition = seconds;
        recheckedPosition = NO;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
        movie.currentPlaybackTime = seconds;
        [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.25];
        return;
    }
    [listening stop];
    [listening release];
    lastPosition = seconds;
    if (![cache reusable]) [self discardCache];
    listening = [[TLListening alloc] initWithStream:stream position:seconds cache:cache delegate:self];
    [listening startPaused:!wantsPlayback];
    if (!suspended) [delegate playbackStateChanged];
}

- (void)checkPosition {
    if (!movie || suspended || pendingPosition < 0 || !ready) return;
    double actual = movie.currentPlaybackTime;
    if (!recheckedPosition && (!isfinite(actual) || fabs(actual-pendingPosition) > 1.0)) {
        TLLog(@"Video seek correcting target=%.2f actual=%.2f", pendingPosition, actual);
        recheckedPosition = YES;
        movie.currentPlaybackTime = pendingPosition;
        [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.5];
        return;
    }
    TLLog(@"Video seek settled target=%.2f actual=%.2f", pendingPosition, actual);
    pendingPosition = -1;
    [self update];
    [self publishPlayback];
    if (movie.playbackState == MPMoviePlaybackStateStopped && wantsPlayback) [self stateChanged:nil];
}

- (void)hideJump {
    jumpDirection = 0;
    [UIView beginAnimations:nil context:nil];
    [UIView setAnimationBeginsFromCurrentState:YES];
    [UIView setAnimationDuration:0.15];
    jumpLabel.alpha = 0;
    [UIView commitAnimations];
}

- (BOOL)stackingJump:(int)direction {
    return jumpDirection == direction && [NSDate timeIntervalSinceReferenceDate]-lastJump <= 0.5;
}

- (void)skipSeconds:(int)seconds {
    if ([self usingSystemFullscreen] || suspended || seeking) return;
    int direction = seconds < 0 ? -1 : 1;
    if (![self stackingJump:direction]) jumpOrigin = jumpTarget = [self playbackPosition];
    double duration = listening ? listening.duration : movie.duration;
    if (duration <= 0 && ![stream.duration isEqualToString:@"Live"]) duration = stream.seconds;
    double target = TLSeekTime(jumpTarget, duration, seconds);
    if (target < 0 || target == jumpTarget) return;
    jumpTarget = target;
    jumpDirection = direction;
    lastJump = [NSDate timeIntervalSinceReferenceDate];
    suppressControls = controls.hidden || controls.alpha == 0;
    [self seek:target];
    [self update];
    [self publishPlayback];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideJump) object:nil];
    jumpLabel.text = [NSString stringWithFormat:@"%+.0f", target-jumpOrigin];
    jumpLabel.alpha = 1;
    [self performSelector:@selector(hideJump) withObject:nil afterDelay:0.5];
}

- (void)pinchScale:(CGFloat)scale {
    if (!movie || !customFullscreen || suspended || seeking) return;
    if ((!fullscreen && scale >= 1.18) || (fullscreen && scale <= 0.85)) [self toggleFullscreen];
}

- (void)beginSeek {
    if (seeking) return;
    seeking = YES;
    jumpDirection = 0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideControls) object:nil];
}

- (void)cancelSeek {
    if (!seeking) return;
    seeking = NO;
    [self update];
    [self showControls];
}

- (void)endSeek {
    if (!seeking) return;
    double duration = listening ? listening.duration : movie.duration;
    if (duration <= 0 && ![stream.duration isEqualToString:@"Live"]) duration = stream.seconds;
    double target = duration * slider.value;
    seeking = NO;
    if (slider.enabled && isfinite(target) && target >= 0) {
        TLLog(@"Scrub target=%.2f duration=%.2f", target, duration);
        [self seek:target];
    }
    [self update];
    [self publishPlayback];
    [self showControls];
}

- (void)fadeControls:(BOOL)show {
    [UIView beginAnimations:nil context:nil];
    [UIView setAnimationBeginsFromCurrentState:YES];
    [UIView setAnimationDuration:0.15];
    controls.alpha = show ? 1 : 0;
    [UIView commitAnimations];
}

- (void)hideControls {
    if (seeking || !(listening ? wantsPlayback : movie.playbackState != MPMoviePlaybackStatePaused)) return;
    [self fadeControls:NO];
}

- (void)showControls {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideControls) object:nil];
    if ([self usingSystemFullscreen] || suspended) return;
    suppressControls = NO;
    controls.hidden = NO;
    [self fadeControls:YES];
    if (listening ? wantsPlayback : movie.playbackState == MPMoviePlaybackStatePlaying)
        [self performSelector:@selector(hideControls) withObject:nil afterDelay:3];
}

- (void)toggleControls {
    if ([self usingSystemFullscreen] || suspended) return;
    if (controls.hidden || controls.alpha == 0) [self showControls];
    else [self hideControls];
}

- (BOOL)usingSystemFullscreen {
    return movie && (!inlinePlayer || (fullscreen && !home));
}

- (void)enteredFullscreen:(NSNotification *)note {
    if (!movie || (note && note.object != movie) || fullscreen) return;
    fullscreen = YES;
    tap.hidden = YES;
    controls.hidden = YES;
    stats.hidden = YES;
    movie.controlStyle = MPMovieControlStyleFullscreen;
    TLImportantLog(@"player native fullscreen entered");
}

- (void)exitedFullscreen:(NSNotification *)note {
    if (!movie || note.object != movie) return;
    fullscreen = NO;
    if (suspended) {
        tap.hidden = NO;
        stats.hidden = NO;
        movie.controlStyle = MPMovieControlStyleNone;
        return;
    }
    movie.controlStyle = MPMovieControlStyleNone;
    [delegate setCustomFullscreenActive:NO];
    tap.hidden = NO;
    stats.hidden = NO;
    [self showControls];
    TLImportantLog(@"player native fullscreen exited");
}

- (void)toggleFullscreen {
    if (!movie || (!fullscreen && ![delegate allowFullscreen])) return;
    if (!fullscreen && !customFullscreen) {
        [self enteredFullscreen:nil];
        [movie setFullscreen:YES animated:YES];
        return;
    }
    [self setCustomFullscreen:!fullscreen animated:YES];
}

- (void)setCustomFullscreen:(BOOL)enter animated:(BOOL)animated {
    UIView *root = [delegate playerHost];
    CGRect startFrame = [self.superview convertRect:self.frame toView:root];
    if (enter) {
        home = self.superview;
        smallFrame = self.frame;
        fullscreen = YES;
        [root addSubview:self];
        [delegate setCustomFullscreenActive:YES];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.frame = startFrame;
    } else {
        fullscreen = NO;
        [delegate setCustomFullscreenActive:NO];
        [home addSubview:self];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        if (animated) self.frame = [root convertRect:startFrame toView:home];
        home = nil;
    }
    if (animated) {
        [UIView beginAnimations:nil context:nil];
        [UIView setAnimationBeginsFromCurrentState:YES];
        [UIView setAnimationDuration:0.2];
    }
    self.frame = enter ? root.bounds : smallFrame;
    if (animated) [UIView commitAnimations];
    [expand setImage:TLPlaybackIcon(enter ? TLCollapseIcon : TLExpandIcon) forState:UIControlStateNormal];
    [self showControls];
}

- (NSString *)statistics {
    if (!stream && !lastStats) return @"Start playback to see stream statistics.";
    return lastStats ?: [NSString stringWithFormat:@"%@\n%@\n%@\n%@\nLast error: %@", videoID, stream.client,
                         listening ? (stream.directAudio ? stream.format : @"Audio Only (AAC)") : stream.format, listening ? [NSString stringWithFormat:@"%@%@", clockText(listening.position), [cache complete] ? @" - Cached" : @""] : [proxy statistics], lastError ?: @"No code reported"];
}

- (void)showStats {
    if (!inlinePlayer || (!movie && !listening)) {
        UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Stats for Nerds" message:[self statistics] delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
        [alert show];
        return;
    }
    if (stats) {
        [stats removeFromSuperview];
        stats = nil;
    } else {
        stats = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        stats.numberOfLines = 5;
        stats.font = [UIFont systemFontOfSize:12];
        stats.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
        stats.textColor = [UIColor whiteColor];
        stats.text = [self statistics];
        [self addSubview:stats];
        [self setNeedsLayout];
    }
}

- (BOOL)statsVisible {
    return stats != nil;
}

- (BOOL)buffering {
    if (!wantsPlayback) return NO;
    if (listening) return [listening buffering];
    return movie && (!ready || buffering);
}

- (BOOL)playing {
    return wantsPlayback;
}

- (void)refreshInlineFrame:(CGRect)frame {
    if (home) {
        smallFrame = frame;
        self.frame = self.superview.bounds;
    } else self.frame = frame;
}

- (void)collapse {
    if (fullscreen && home) [self setCustomFullscreen:NO animated:NO];
    else if (fullscreen && inlinePlayer) [movie setFullscreen:NO animated:NO];
}

- (void)willResignActive {
    if (listening) {
        if (!TLBackgroundEnabled() && wantsPlayback) [self togglePlay];
        return;
    }
    if (!movie || !inlinePlayer || suspended) return;
    resumeInBackground = wantsPlayback && ready && TLBackgroundEnabled();
    position = movie.currentPlaybackTime;
    wasFullscreen = fullscreen;
}

- (void)enterBackground {
    if (listening) {
        if (!TLBackgroundEnabled() && wantsPlayback) [self togglePlay];
        suspended = YES;
        [self publishPlayback];
        [self updateIdleTimer];
        [timer invalidate];
        timer = nil;
        return;
    }
    if (!movie || !inlinePlayer || suspended) return;
    suspended = YES;
    if (home) [self collapse];
    [timer invalidate];
    timer = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    NSURL *url = resumeInBackground ? [proxy audioURL] : nil;
    if (!url || !audioActive) {
        wantsPlayback = NO;
        [movie pause];
        [self publishPlayback];
        TLImportantLog(@"background paused separateAudio=%d", url != nil);
        return;
    }
    // iOS can send a pause between willResignActive and didEnterBackground.
    wantsPlayback = resumeInBackground;
    [self collapse];
    [movie stop];
    // The audio controller must start at the saved offset, even on a fast local response.
    audioMovie = [[MPMoviePlayerController alloc] initWithContentURL:url];
    if (!audioMovie) {
        wantsPlayback = NO;
        return;
    }
    if ([audioMovie respondsToSelector:@selector(setUseApplicationAudioSession:)])
        audioMovie.useApplicationAudioSession = YES;
    audioMovie.shouldAutoplay = NO;
    audioMovie.movieSourceType = MPMovieSourceTypeStreaming;
    if (stream.videoList.ended && isfinite(position) && position > 0)
        audioMovie.initialPlaybackTime = position;
    if ([delegate loopEnabled] && stream.videoList.ended) audioMovie.repeatMode = MPMovieRepeatModeOne;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(audioFinished:)
        name:MPMoviePlayerPlaybackDidFinishNotification object:audioMovie];
    TLImportantLog(@"background audio format=%d position=%.2f", stream.audioFormat, position);
    [audioMovie play];
    [self publishPlayback];
}

- (void)audioFinished:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(audioFinished:) withObject:note waitUntilDone:NO];
        return;
    }
    if (!audioMovie || note.object != audioMovie || !suspended) return;
    NSNumber *code = [[note userInfo] objectForKey:@"MPMoviePlayerPlaybackDidFinishReasonUserInfoKey"];
    NSInteger reason = code ? [code integerValue] : -1;
    TLImportantLog(@"background audio finished reason=%ld", (long)reason);
    BOOL completed = reason == 0 || (!code && stream.videoList.ended &&
        audioMovie.playbackState == MPMoviePlaybackStateStopped && wantsPlayback);
    if (completed && !playbackError(note)) {
        if (wantsPlayback && TLBackgroundEnabled() && [delegate loopEnabled]) {
            position = 0;
            backgroundLoop = YES;
            if (audioMovie.playbackState != MPMoviePlaybackStatePlaying) {
                audioMovie.initialPlaybackTime = 0;
                [audioMovie play];
            }
            [self publishPlayback];
            TLImportantLog(@"Background video audio loop");
            return;
        }
        id<TLPlayerDelegate> target = delegate;
        [self stop];
        [target playbackEnded:TLCompleted];
        return;
    }
    wantsPlayback = NO;
    [self publishPlayback];
}

- (void)becomeActive {
    if (listening) {
        suspended = NO;
        if (wantsPlayback) [self markReady];
        [self stateChanged:nil];
        return;
    }
    if (!suspended) return;
    BOOL resume = wantsPlayback;
    if (audioMovie) {
        double current = audioMovie.currentPlaybackTime;
        if (audioMovie.playbackState == MPMoviePlaybackStatePaused) resume = NO;
        if (isfinite(current) && (current > 0 || backgroundLoop || audioMovie.repeatMode == MPMovieRepeatModeOne))
            position = MAX(0, current);
        backgroundLoop = NO;
        [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:audioMovie];
        [audioMovie stop];
        [audioMovie release];
        audioMovie = nil;
        movie.initialPlaybackTime = stream.videoList.ended && isfinite(position) && position > 0 ? position : -1;
        pendingPosition = movie.initialPlaybackTime;
        recheckedPosition = NO;
        if (wasFullscreen && !fullscreen && resume && [delegate allowFullscreen]) [self toggleFullscreen];
    } else if (isfinite(position) && position >= 0 && movie.playbackState == MPMoviePlaybackStateStopped) {
        movie.initialPlaybackTime = position;
    }
    suspended = resumeInBackground = wasFullscreen = NO;
    wantsPlayback = resume;
    if (resume) [movie play];
    else [movie pause];
    if (pendingPosition >= 0) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
        [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.35];
    }
    if (movie && resume && movie.playbackState != MPMoviePlaybackStateStopped) [self stateChanged:nil];
    else if (movie && !resume) {
        [playButton setImage:TLPlaybackIcon(TLPlayIcon) forState:UIControlStateNormal];
        [self showControls];
    }
    TLImportantLog(@"foreground playback resume=%d position=%.2f", resume, position);
}

- (void)clearConnections {
    [proxy clearConnections];
}

- (void)stop {
    [self clearPlaybackInfo];
    if (movie) TLImportantLog(@"player stop ready=%d position=%.2f duration=%.2f expected=%.2f proxy=%@",
                              ready, lastPosition, inlinePlayer ? movie.duration : 0, stream.seconds, [proxy statistics]);
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [timer invalidate];
    timer = nil;
    BOOL native = [self usingSystemFullscreen];
    [self collapse];
    fullscreen = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [audioMovie stop];
    [audioMovie release];
    audioMovie = nil;
    suspended = resumeInBackground = wasFullscreen = wantsPlayback = buffering = backgroundLoop = NO;
    [movie stop];
    [movie release];
    movie = nil;
    if (native) [delegate setCustomFullscreenActive:NO];
    [listening stop];
    [self updateIdleTimer];
    if (audioActive) {
        OSStatus result = AudioSessionSetActive(FALSE);
        TLImportantLog(@"audio deactivate=%ld", (long)result);
        audioActive = NO;
    }
    if ((proxy || listening) && !lastStats) lastStats = [[self statistics] copy];
    [listening release];
    listening = nil;
    audioArt = nil;
    [proxy stop];
    [proxy release];
    proxy = nil;
    [stream release];
    stream = nil;
    for (UIView *child in self.subviews) [child removeFromSuperview];
    controls = nil;
    tap = nil;
    stats = nil;
    playButton = nil;
    jumpLabel = nil;
    expand = nil;
    slider = nil;
    timeLabel = nil;
    seeking = suppressControls = NO;
    pendingPosition = -1;
    jumpDirection = 0;
    delegate = nil;
}

- (void)dealloc {
    [self stop];
    [self discardCache];
    [lastStats release];
    [lastError release];
    [videoID release];
    [super dealloc];
}
@end
