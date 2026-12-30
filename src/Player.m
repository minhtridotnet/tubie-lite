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
- (BOOL)installMovie:(NSURL *)url position:(double)seconds paused:(BOOL)paused;
- (void)restoreMovie:(double)seconds paused:(BOOL)paused;
- (void)checkRotation;
- (void)cancelRotationCheck;
- (void)minimize;
- (void)checkBackgroundMovie;
- (void)finishAudioHandoff;
- (void)finishVideoHandoff;
- (void)releaseListening;
- (void)hideJump;
- (void)pinchScale:(CGFloat)scale;
@end

// A touch surface also works on iPhone OS 3.1, before gesture recognizers.
@interface TLPlayerSurface : UIView {
    CGPoint origin, secondOrigin;
    UITouch *firstFinger;
    CGFloat initialDistance, pinchScale;
    BOOL multiple, moved, waitingForRelease;
    NSTimeInterval touchStart;
}
@end

@implementation TLPlayerSurface
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    NSSet *all = [event touchesForView:self];
    if ([all count] == 1) {
        multiple = moved = waitingForRelease = NO;
        touchStart = [[touches anyObject] timestamp];
        origin = [[touches anyObject] locationInView:self];
        return;
    }
    if (multiple || [all count] != 2) {
        multiple = moved = YES;
        initialDistance = 0;
        waitingForRelease = NO;
        return;
    }
    multiple = YES;
    pinchScale = 1;
    NSArray *pair = [all allObjects];
    firstFinger = [pair objectAtIndex:0];
    origin = [firstFinger locationInView:self];
    secondOrigin = [[pair objectAtIndex:1] locationInView:self];
    initialDistance = hypotf(origin.x-secondOrigin.x, origin.y-secondOrigin.y);
    if ([touches count] == 2) touchStart = [firstFinger timestamp];
}

- (void)trackTouches:(NSSet *)touches event:(UIEvent *)event {
    for (UITouch *touch in touches) {
        CGPoint point = [touch locationInView:self];
        CGPoint start = multiple && touch != firstFinger ? secondOrigin : origin;
        if (hypotf(point.x-start.x, point.y-start.y) > (multiple ? 8 : 12)) moved = YES;
    }
    if (!multiple || initialDistance <= 0 || pinchScale != 1) return;
    NSArray *pair = [[event touchesForView:self] allObjects];
    if ([pair count] != 2) return;
    CGPoint a = [[pair objectAtIndex:0] locationInView:self];
    CGPoint b = [[pair objectAtIndex:1] locationInView:self];
    CGFloat scale = hypotf(a.x-b.x, a.y-b.y) / initialDistance;
    // Once a pinch crosses its threshold, releasing either finger commits it.
    if (scale >= 1.18 || scale <= 0.85) pinchScale = scale;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    [self trackTouches:touches event:event];
}

- (void)singleTap {
    [(TLPlayer *)self.superview toggleControls];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    TLPlayer *player = (TLPlayer *)self.superview;
    if (multiple) {
        [self trackTouches:touches event:event];
        if (initialDistance > 0) {
            initialDistance = 0;
            if (pinchScale != 1) {
                [player pinchScale:pinchScale];
                return;
            }
            waitingForRelease = YES;
            if ([touches count] == 1) return;
        }
        if (!waitingForRelease) return;
        waitingForRelease = NO;
        for (UITouch *touch in touches) {
            if (touch.timestamp - touchStart > 0.28) moved = YES;
        }
        if (!moved) [player togglePlay];
        return;
    }
    UITouch *touch = [touches anyObject];
    CGPoint end = [touch locationInView:self];
    CGFloat dy = end.y-origin.y;
    if (dy > 36 && dy > fabsf(end.x-origin.x)*1.5) {
        [player minimize];
        return;
    }
    if (moved) return;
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
    waitingForRelease = NO;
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
    // iPhone OS 3.2 has UIScreen.scale but lacks the iOS 4 drawing function.
    void (*beginScaled)(CGSize, BOOL, CGFloat) = dlsym(RTLD_DEFAULT, "UIGraphicsBeginImageContextWithOptions");
    if (beginScaled) beginScaled(size, NO, 0);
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
    UIImage *image = [delegate videoArtwork];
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
    double time = [self playbackPosition];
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
    CGFloat extra = movie ? 40 : 0;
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
    if (!wantsPlayback) return TLPlaybackTime(0, lastPosition, pendingPosition);
    if (listening && !warmingAudio) {
        // A temporarily unavailable AudioQueue clock reports the track's start
        // offset. An explicit audio seek sets lastPosition to the new offset.
        double sample = TLPlaybackTime(listening.position, lastPosition, -1);
        return MAX(lastPosition, sample);
    }
    return TLPlaybackTime(movie.currentPlaybackTime, lastPosition, pendingPosition);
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
    return listening != nil && !movie;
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
    if (source == listening && !suspended && !movie) [delegate playbackStateChanged];
}

- (void)audioReady:(TLListening *)source {
    if (source != listening) return;
    if (movie) {
        audioPrimed = YES;
        TLImportantLog(@"background audio ready position=%.2f", source.position);
        if (suspended && warmingAudio) [self checkBackgroundMovie];
        return;
    }
    if (suspended) return;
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
    if (status == TLStorageFailed && cache && warmingAudio) {
        [self discardCache];
        [self releaseListening];
        listening = [[TLListening alloc] initWithStream:stream position:position cache:nil delegate:self];
        warmingAudio = YES;
        [listening prime];
        return;
    }
    if (status && movie && (warmingAudio || preparingVideo)) {
        if (!warmingAudio) position = source.position;
        TLImportantLog(@"handoff audio failed code=%ld", (long)status);
        [self releaseListening];
        if (preparingVideo) [self finishVideoHandoff];
        else if (suspended && movie.playbackState != MPMoviePlaybackStatePlaying) {
            wantsPlayback = NO;
            [self publishPlayback];
        }
        return;
    }
    if (status && suspended && movie && !(status == TLStorageFailed && cache)) {
        position = [self playbackPosition];
        lastPosition = position;
        [self releaseListening];
        wantsPlayback = NO;
        TLImportantLog(@"background audio failed code=%ld paused=%.2f", (long)status, position);
        [self publishPlayback];
        return;
    }
    if (status == TLStorageFailed && cache) {
        [self discardCache];
        [self seek:suspended && movie ? source.position : lastPosition];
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

- (NSURL *)startProxy {
    [proxy stop];
    [proxy release];
    proxy = [[TLProxy alloc] init];
    BOOL legacyPlayer = ![MPMoviePlayerController instancesRespondToSelector:@selector(view)];
    return [proxy start:stream bufferSegments:legacyPlayer];
}

- (BOOL)start:(TLStream *)source video:(NSString *)video position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target {
    [self discardCache];
    [self prepare:source video:video delegate:target];
    NSURL *url = [self startProxy];
    if (url && [self installMovie:url position:seconds paused:paused]) return YES;
    [self stop];
    return NO;
}

- (BOOL)installMovie:(NSURL *)url position:(double)seconds paused:(BOOL)paused {
    movie = [[MPMoviePlayerController alloc] initWithContentURL:url];
    if (!movie) return NO;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(finished:) name:MPMoviePlayerPlaybackDidFinishNotification object:movie];
    inlinePlayer = [movie respondsToSelector:@selector(view)];
    TLImportantLog(@"player start video=%@ client=%@ format=%@ inline=%d", videoID, stream.client, stream.format, inlinePlayer);
    if (inlinePlayer) {
        if (!preparingVideo) wantsPlayback = !paused;
        // During a handoff the AAC clock is still advancing. Start preparing at
        // zero and apply its final position once, after the movie becomes ready.
        if (!preparingVideo && seconds > 0 && ![stream.duration isEqualToString:@"Live"]) {
            pendingPosition = lastPosition = seconds;
            movie.initialPlaybackTime = seconds;
            TLLog(@"Video handoff requested=%.2f paused=%d", seconds, paused);
        }
        if (paused) movie.shouldAutoplay = NO;
        BOOL firstStart = !controls;
        if (firstStart) customFullscreen = [[NSUserDefaults standardUserDefaults] boolForKey:@"CustomFullscreen"];
        if (TLBackgroundSupported() && [movie respondsToSelector:@selector(setUseApplicationAudioSession:)])
            movie.useApplicationAudioSession = YES;
        movie.controlStyle = MPMovieControlStyleNone;
        movie.view.frame = self.bounds;
        movie.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self insertSubview:movie.view atIndex:0];
        if (firstStart) [self buildControls];
        [center addObserver:self selector:@selector(stateChanged:) name:MPMoviePlayerPlaybackStateDidChangeNotification object:movie];
        [center addObserver:self selector:@selector(loadChanged:) name:MPMoviePlayerLoadStateDidChangeNotification object:movie];
        if (!customFullscreen) {
            [center addObserver:self selector:@selector(enteredFullscreen:) name:MPMoviePlayerWillEnterFullscreenNotification object:movie];
            [center addObserver:self selector:@selector(exitedFullscreen:) name:MPMoviePlayerDidExitFullscreenNotification object:movie];
        }
        [self setNeedsLayout];
        [self showControls];
        if (firstStart && !paused && seconds <= 0 && [delegate allowFullscreen] && [[NSUserDefaults standardUserDefaults] boolForKey:@"StartFullscreen"]) [self toggleFullscreen];
    } else {
        [center addObserver:self selector:@selector(preloaded:) name:@"MPMoviePlayerContentPreloadDidFinishNotification" object:movie];
    }
    if (paused && inlinePlayer) {
        [playButton setImage:TLPlaybackIcon(TLPlayIcon) forState:UIControlStateNormal];
        [movie prepareToPlay];
    } else [movie play];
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
    if (movie && !cache && TLBackgroundEnabled() && stream.audioList && stream.audioFormat)
        cache = [[TLAudioCache alloc] initWithStream:stream position:[self playbackPosition]];
    if (preparingVideo) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(finishVideoHandoff) object:nil];
        [self performSelector:@selector(finishVideoHandoff) withObject:nil afterDelay:0.15];
    } else if (movie && pendingPosition >= 0) {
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
    if (!buffering && (state & (MPMovieLoadStatePlayable | MPMovieLoadStatePlaythroughOK))) {
        if (ready && pendingPosition >= 0 && !preparingVideo) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
            [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.25];
        }
        [self markReady];
    }
    [delegate playbackStateChanged];
}

- (void)finished:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:@selector(finished:) withObject:note waitUntilDone:NO];
        return;
    }
    if (!movie || note.object != movie) return;
    if (suspended && listening && !warmingAudio) return;
    NSDictionary *info = [note userInfo];
    NSNumber *reason = [info objectForKey:@"MPMoviePlayerPlaybackDidFinishReasonUserInfoKey"];
    NSError *failure = playbackError(note);
    id rawError = [info objectForKey:@"error"];
    BOOL explicitError = failure || rawError != nil;
    BOOL proxyFailed = [proxy failed];
    TLPlaybackOutcome outcome = TLFinishOutcome(reason ? [reason intValue] : -1, explicitError,
                                                ready, [proxy sentMedia], proxyFailed);
    if ((outcome == TLPlaybackError || outcome == TLCompleted) && proxyFailed) outcome = TLNetworkError;
    // A paused HLS request can fail during sleep or just after the app wakes.
    if (TLRecoverPausedFinish(pausedInBackground, suspended, outcome)) {
        if (suspended) interruptedMovie = YES;
        else [self restoreMovie:lastPosition paused:!wantsPlayback];
        return;
    }
    if (suspended && (!reason || [reason integerValue] != MPMovieFinishReasonPlaybackEnded)) {
        [self checkBackgroundMovie];
        return;
    }
    if (checkingRotation && !explicitError && !proxyFailed &&
        (!reason || [reason integerValue] == MPMovieFinishReasonUserExited)) {
        TLImportantLog(@"deferred unexpected finish reason=%@", reason ?: @"missing");
        return;
    }
    if (!reason && !explicitError && inlinePlayer && ready && !proxyFailed &&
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
    if ((!movie && !listening) || (note && note.object != movie)) return;
    if (suspended) {
        if (movie && (!listening || warmingAudio)) [self checkBackgroundMovie];
        return;
    }
    if (pauseRequestedAt && movie.playbackState == MPMoviePlaybackStatePaused) {
        TLImportantLog(@"movie pause confirmed elapsed=%ldms position=%.2f", TLMillisSince(pauseRequestedAt), lastPosition);
        pauseRequestedAt = 0;
    }
    TLLog(@"player state=%ld", movie ? (long)movie.playbackState : (long)wantsPlayback);
    if ((preparingVideo || restoringPause) && movie.playbackState == MPMoviePlaybackStatePlaying) {
        if (!pauseRequestedAt) [movie pause];
        return;
    }
    if (preparingVideo) return;
    if (movie && !away && !checkingRotation && !warmingAudio && ready && wantsPlayback &&
        pendingPosition < 0 && movie.playbackState == MPMoviePlaybackStateStopped) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkStopped:) object:movie];
        [self performSelector:@selector(checkStopped:) withObject:movie afterDelay:0.5];
    }
    BOOL playing = !movie ? wantsPlayback : movie.playbackState == MPMoviePlaybackStatePlaying;
    if (playing && movie) {
        pausedInBackground = NO;
        buffering = NO;
        if ([self usingSystemFullscreen]) wantsPlayback = YES;
        [self markReady];
    } else if (movie && movie.playbackState == MPMoviePlaybackStatePaused && note && [self usingSystemFullscreen] &&
               !checkingRotation && !away && !warmingAudio) {
        wantsPlayback = NO;
        lastPosition = [self savedPosition];
    } else if (movie && movie.playbackState == MPMoviePlaybackStateInterrupted) buffering = YES;
    [self updateIdleTimer];
    [delegate playbackStateChanged];
    [playButton setImage:TLPlaybackIcon(wantsPlayback ? TLPauseIcon : TLPlayIcon) forState:UIControlStateNormal];
    [timer invalidate];
    timer = nil;
    if (playing && wantsPlayback && self.window)
        timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self update];
    if (!suppressControls) [self showControls];
}

- (void)checkStopped:(MPMoviePlayerController *)source {
    if (!movie || source != movie || suspended || away || checkingRotation || warmingAudio ||
        !wantsPlayback || movie.playbackState != MPMoviePlaybackStateStopped) return;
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
    if (movie && pendingPosition >= 0 && ready && !buffering && movie.currentPlaybackTime > 0)
        [self checkPosition];
    if (movie && !away && ready && wantsPlayback && pendingPosition < 0 && movie.playbackState == MPMoviePlaybackStateStopped) {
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
    if (isfinite(position) && position >= 0) lastPosition = position;
    slider.enabled = isfinite(duration) && duration > 0 && isfinite(position) && position >= 0;
    if (!seeking) slider.value = slider.enabled && isfinite(position) ? position/duration : 0;
    timeLabel.text = [NSString stringWithFormat:@"%@ / %@", clockText(position), slider.enabled ? clockText(duration) : @"Live"];
    if (stats) stats.text = [self statistics];
}

- (void)togglePlay {
    if (!movie && !listening) return;
    if (suspended && !TLBackgroundEnabled()) return;
    suppressControls = NO;
    [self cancelRotationCheck];
    if (warmingAudio && !suspended) [self releaseListening];
    if (wantsPlayback) {
        lastPosition = [self playbackPosition];
        position = lastPosition;
        [timer invalidate];
        timer = nil;
    }
    wantsPlayback = !wantsPlayback;
    restoringPause = !wantsPlayback && movie != nil;
    if (suspended) resumeInBackground = wantsPlayback;
    pauseRequestedAt = restoringPause && !listening ? [NSDate timeIntervalSinceReferenceDate] : 0;
    if (listening && !warmingAudio) [listening setPaused:!wantsPlayback];
    else if (wantsPlayback) [movie play];
    else [movie pause];
    TLImportantLog(@"user %@ position=%.2f", wantsPlayback ? @"play" : @"pause", lastPosition);
    if (suspended) {
        [self publishPlayback];
        return;
    }
    [playButton setImage:TLPlaybackIcon(wantsPlayback ? TLPauseIcon : TLPlayIcon) forState:UIControlStateNormal];
    [self updateIdleTimer];
    [self update];
    [self showControls];
    [delegate playbackStateChanged];
}

- (void)seekMovie:(double)seconds handoff:(BOOL)handoff {
    pendingPosition = lastPosition = seconds;
    // A handoff should issue a single seek, even if the HLS clock lags.
    handoffSeekStarted = handoff ? [NSDate timeIntervalSinceReferenceDate] : 0;
    recheckedPosition = handoff;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
    movie.currentPlaybackTime = seconds;
    [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.25];
}

- (void)seek:(double)seconds {
    if (warmingAudio && !suspended) [self releaseListening];
    if (!listening) {
        [self seekMovie:seconds handoff:NO];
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
    if (!movie || suspended || preparingVideo || pendingPosition < 0 || !ready) return;
    if (buffering || (movie.loadState & MPMovieLoadStateStalled)) return;
    double actual = movie.currentPlaybackTime;
    if (handoffSeekStarted > 0) {
        double elapsed = TLMillisSince(handoffSeekStarted) / 1000.0;
        if (!TLHandoffClockReady(actual, pendingPosition, elapsed)) {
            // Once the grace period expires, normal playback ticks or a new
            // load notification will check for a valid clock.
            if (elapsed >= 2) return;
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
            [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.25];
            return;
        }
        TLImportantLog(@"foreground movie clock target=%.2f actual=%.2f elapsed=%.2f",
                       pendingPosition, actual, elapsed);
        handoffSeekStarted = 0;
    }
    if (!recheckedPosition && (!isfinite(actual) || fabs(actual-pendingPosition) > 1.0)) {
        TLLog(@"Video seek correcting target=%.2f actual=%.2f", pendingPosition, actual);
        recheckedPosition = YES;
        movie.currentPlaybackTime = pendingPosition;
        if (restoringPause) [movie pause];
        [self performSelector:@selector(checkPosition) withObject:nil afterDelay:0.5];
        return;
    }
    if (!isfinite(actual) || actual < 0 || (actual == 0 && pendingPosition > 0)) {
        TLLog(@"Waiting for video clock target=%.2f actual=%.2f", pendingPosition, actual);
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

- (void)minimize {
    if (!fullscreen && !suspended && !seeking) [delegate minimizePlayback];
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
    restoringPause = NO;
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
    if (listening && !warmingAudio) return [listening buffering];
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

- (double)savedPosition {
    if (listening && !warmingAudio) return [self playbackPosition];
    return TLPlaybackTime(movie.currentPlaybackTime, lastPosition, pendingPosition);
}

- (void)restoreMovie:(double)seconds paused:(BOOL)paused {
    BOOL recoveringPause = pausedInBackground;
    pausedInBackground = NO;
    NSURL *url = recoveringPause ? nil : [[movie.contentURL retain] autorelease];
    if (recoveringPause) {
        TLImportantLog(@"recovering interrupted movie position=%.2f paused=%d", seconds, paused);
        if (![cache reusable]) [self discardCache];
    }
    [self cancelRotationCheck];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPosition) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkStopped:) object:movie];
    [timer invalidate];
    timer = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:movie];
    [movie stop];
    [movie.view removeFromSuperview];
    [movie release];
    movie = nil;
    if (recoveringPause) url = [self startProxy];
    ready = buffering = NO;
    recheckedPosition = recoveringPause;
    pendingPosition = -1;
    handoffSeekStarted = 0;
    lastPosition = preparingVideo ? seconds : 0;
    restoringPause = paused;
    started = [NSDate timeIntervalSinceReferenceDate];
    if (!url || ![self installMovie:url position:seconds paused:paused]) {
        id<TLPlayerDelegate> target = delegate;
        [self stop];
        [target playbackEnded:TLPlaybackError];
        return;
    }
    if (!movie) return;
    [self update];
    [delegate playbackStateChanged];
}

- (void)cancelRotationCheck {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkRotation) object:nil];
    checkingRotation = NO;
}

- (void)leaveInline {
    if (!movie || !inlinePlayer || suspended) return;
    [self cancelRotationCheck];
    away = YES;
    lastPosition = [self savedPosition];
    TLImportantLog(@"miniplayer video position=%.2f playing=%d", lastPosition, wantsPlayback);
}

- (void)returnToInline {
    if (!away || !movie || suspended) return;
    away = NO;
    movie.view.frame = self.bounds;
    [movie.view setNeedsLayout];
    [self setNeedsLayout];
    TLImportantLog(@"miniplayer return state=%ld position=%.2f", (long)movie.playbackState, [self savedPosition]);
    if (preparingVideo || !ready || !wantsPlayback) {
        [self update];
        return;
    }
    if (!buffering && movie.playbackState == MPMoviePlaybackStateStopped) {
        // A stopped controller can restart at zero. Only recover on a confirmed stop.
        [self restoreMovie:[self savedPosition] paused:NO];
        return;
    }
    if (!buffering && movie.playbackState == MPMoviePlaybackStatePaused) [movie play];
    [self stateChanged:nil];
}

- (void)willRotate {
    [self cancelRotationCheck];
    if (!movie || !inlinePlayer || suspended || preparingVideo || !ready || !wantsPlayback || [self usingSystemFullscreen]) return;
    checkingRotation = YES;
    rotationPosition = [self savedPosition];
    TLImportantLog(@"rotation begin state=%ld position=%.2f", (long)movie.playbackState, rotationPosition);
}

- (void)didRotate {
    if (!movie || !inlinePlayer || suspended || [self usingSystemFullscreen]) {
        [self cancelRotationCheck];
        return;
    }
    movie.view.frame = self.bounds;
    [movie.view setNeedsLayout];
    [self setNeedsLayout];
    if (!checkingRotation) {
        [self update];
        return;
    }
    [self performSelector:@selector(checkRotation) withObject:nil afterDelay:1.2];
}

- (void)checkRotation {
    if (!checkingRotation || !movie || suspended || !wantsPlayback || !self.window) {
        [self cancelRotationCheck];
        return;
    }
    MPMoviePlaybackState state = movie.playbackState;
    double current = movie.currentPlaybackTime;
    BOOL detached = movie.view.superview != self || !movie.view.window;
    BOOL stalled = buffering || (movie.loadState & MPMovieLoadStateStalled) ||
                   state == MPMoviePlaybackStateInterrupted || pendingPosition >= 0;
    BOOL frozen = !isfinite(current) || current <= rotationPosition + 0.05;
    NSString *reason = @"rotation";
    TLImportantLog(@"%@ settled state=%ld position=%.2f detached=%d stalled=%d", reason, (long)state, current, detached, stalled);
    [self cancelRotationCheck];
    if (!detached && (stalled || (state == MPMoviePlaybackStatePlaying && !frozen))) {
        [self stateChanged:nil];
        return;
    }
    double end = movie.duration;
    if (!isfinite(end) || end <= 0) end = stream.seconds;
    double saved = MAX(rotationPosition, [self savedPosition]);
    if (end > 0 && saved >= end-1 && state == MPMoviePlaybackStateStopped) {
        [self checkStopped:movie];
        return;
    }
    TLImportantLog(@"%@ recovery position=%.2f", reason, saved);
    [self restoreMovie:saved paused:NO];
}

- (void)releaseListening {
    [listening stop];
    [listening release];
    listening = nil;
    warmingAudio = audioPrimed = NO;
}

- (void)willResignActive {
    if (suspended) return;
    if (!movie && listening) {
        if (!TLBackgroundEnabled() && wantsPlayback) [self togglePlay];
        return;
    }
    if (!movie || !inlinePlayer) return;
    [self cancelRotationCheck];
    if (warmingAudio) [self releaseListening];
    if (preparingVideo) [self finishVideoHandoff];
    if (!movie) return;
    resumeInBackground = wantsPlayback && TLBackgroundEnabled();
    interruptedMovie = NO;
    position = wantsPlayback ? [self savedPosition] : [self playbackPosition];
    lastPosition = position;
    TLImportantLog(@"resign active intent=%d enabled=%d state=%ld position=%.2f",
                   wantsPlayback, TLBackgroundEnabled(), (long)movie.playbackState, position);
    wasFullscreen = fullscreen;
    if (!resumeInBackground || !stream.audioList || !stream.audioFormat || !audioActive) return;
    double start = stream.audioList.ended ? position : 0;
    if (![cache reusable]) [self discardCache];
    listening = [[TLListening alloc] initWithStream:stream position:start cache:cache delegate:self];
    warmingAudio = YES;
    [listening prime];
    TLImportantLog(@"background audio preparing position=%.2f", start);
}

- (void)checkBackgroundMovie {
    if (!suspended || !movie || !wantsPlayback || (listening && !warmingAudio)) return;
    MPMoviePlaybackState state = movie.playbackState;
    if (state == MPMoviePlaybackStatePlaying) {
        interruptedMovie = NO;
        lastPosition = [self savedPosition];
        return;
    }
    if (state != MPMoviePlaybackStatePaused && state != MPMoviePlaybackStateStopped &&
        state != MPMoviePlaybackStateInterrupted) return;
    if (!interruptedMovie) {
        interruptedMovie = YES;
        position = [self savedPosition];
        lastPosition = position;
        TLImportantLog(@"background interruption state=%ld position=%.2f audioReady=%d",
                       (long)state, position, audioPrimed);
    }
    if (audioPrimed && warmingAudio) [self finishAudioHandoff];
}

- (void)finishAudioHandoff {
    if (!movie || !listening || !warmingAudio || !suspended || !interruptedMovie || !wantsPlayback) return;
    double current = [self savedPosition];
    if (current > position) position = current;
    lastPosition = position;
    warmingAudio = NO;
    [movie stop];
    OSStatus active = AudioSessionSetActive(TRUE);
    if (active) TLImportantLog(@"background audio session activation=%ld", (long)active);
    if (stream.audioList.ended && position-listening.position > 0.35 && [cache reusable]) {
        [self seek:position];
    } else {
        [listening setPaused:!wantsPlayback];
    }
    TLImportantLog(@"background audio handoff position=%.2f", position);
    [self publishPlayback];
}

- (void)enterBackground {
    if (suspended || (!listening && (!movie || !inlinePlayer))) return;
    suspended = YES;
    [timer invalidate];
    timer = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    jumpDirection = 0;
    jumpLabel.alpha = 0;
    seeking = NO;
    if (!movie) {
        [self publishPlayback];
        [self updateIdleTimer];
        return;
    }
    BOOL native = [self usingSystemFullscreen];
    [self collapse];
    if (native) {
        fullscreen = NO;
        tap.hidden = stats.hidden = NO;
        [delegate setCustomFullscreenActive:NO];
    }
    wantsPlayback = resumeInBackground;
    pausedInBackground = !wantsPlayback;
    if (!wantsPlayback) {
        [self releaseListening];
        if (movie.playbackState != MPMoviePlaybackStatePaused) [movie pause];
        TLImportantLog(@"background paused position=%.2f", position);
    } else {
        TLImportantLog(@"background movie state=%ld position=%.2f fallback=%d",
                       (long)movie.playbackState, position, warmingAudio);
        [self checkBackgroundMovie];
    }
    [self publishPlayback];
}

- (void)finishVideoHandoff {
    if (!preparingVideo || !movie) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(finishVideoHandoff) object:nil];
    preparingVideo = NO;
    double current = listening ? [self playbackPosition] : position;
    double audioDuration = listening.duration;
    [self releaseListening];
    lastPosition = current;
    restoringPause = !wantsPlayback;
    if (stream.audioList.ended && current > 0) [self seekMovie:current handoff:YES];
    if (wantsPlayback) [movie play];
    else [movie pause];
    TLImportantLog(@"foreground video handoff position=%.2f audioDuration=%.2f movieDuration=%.2f resume=%d",
                   current, audioDuration, movie.duration, wantsPlayback);
    [self stateChanged:nil];
}

- (void)becomeActive {
    if (!suspended) {
        if (warmingAudio) [self releaseListening];
        return;
    }
    suspended = NO;
    if (!movie && listening) {
        if (wantsPlayback) [self markReady];
        [self stateChanged:nil];
        return;
    }
    if (!movie) return;
    BOOL expandAgain = wasFullscreen && [delegate allowFullscreen];
    resumeInBackground = wasFullscreen = NO;
    if (warmingAudio) [self releaseListening];
    if (!listening) {
        MPMoviePlaybackState state = movie.playbackState;
        if (wantsPlayback) position = [self savedPosition];
        lastPosition = position;
        if (pausedInBackground && !wantsPlayback && stream.expires > 0 &&
            stream.expires <= [NSDate timeIntervalSinceReferenceDate] + 10) {
            TLImportantLog(@"refreshing expired paused stream position=%.2f", position);
            [delegate refreshPausedMovieAt:position];
            return;
        }
        BOOL recover = pausedInBackground && (interruptedMovie || [proxy failed] ||
                        state == MPMoviePlaybackStateInterrupted || state == MPMoviePlaybackStateStopped);
        interruptedMovie = NO;
        TLImportantLog(@"foreground movie state=%ld intent=%d position=%.2f", (long)state, wantsPlayback, position);
        if (recover || (state == MPMoviePlaybackStateStopped && ready)) {
            [self restoreMovie:position paused:!wantsPlayback];
        } else {
            if (wantsPlayback && state != MPMoviePlaybackStatePlaying) [movie play];
            if (!wantsPlayback && state == MPMoviePlaybackStatePlaying) [movie pause];
            [self stateChanged:nil];
        }
        if (movie && expandAgain && !fullscreen) [self toggleFullscreen];
        return;
    }
    position = [self playbackPosition];
    BOOL resume = wantsPlayback;
    preparingVideo = resume;
    if (!preparingVideo) [self releaseListening];
    TLImportantLog(@"foreground playback resume=%d position=%.2f", resume, position);
    if (preparingVideo) [self performSelector:@selector(finishVideoHandoff) withObject:nil afterDelay:5];
    [self restoreMovie:position paused:!resume || preparingVideo];
    if (movie && expandAgain && !fullscreen) [self toggleFullscreen];
    if (movie) [self publishPlayback];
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
    suspended = resumeInBackground = wasFullscreen = wantsPlayback = buffering = NO;
    checkingRotation = restoringPause = pausedInBackground = NO;
    pauseRequestedAt = 0;
    away = warmingAudio = audioPrimed = preparingVideo = interruptedMovie = NO;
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
    handoffSeekStarted = 0;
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
