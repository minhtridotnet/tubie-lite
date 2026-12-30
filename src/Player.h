#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import "Proxy.h"
#import "Listening.h"

typedef enum { TLPlayIcon, TLPauseIcon, TLExpandIcon, TLCollapseIcon, TLCloseIcon, TLReplayIcon } TLControlIcon;
UIImage *TLPlaybackIcon(TLControlIcon icon);
BOOL TLBackgroundSupported(void);
BOOL TLBackgroundEnabled(void);

@protocol TLPlayerDelegate <NSObject>
- (void)playbackReady;
- (void)refreshPausedMovieAt:(double)seconds;
- (void)minimizePlayback;
- (void)playbackStateChanged;
- (UIView *)playerHost;
- (BOOL)allowFullscreen;
- (BOOL)loopEnabled;
- (BOOL)isShort;
- (NSString *)videoTitle;
- (NSString *)videoChannel;
- (UIImage *)videoArtwork;
- (void)setCustomFullscreenActive:(BOOL)active;
- (void)playbackEnded:(TLPlaybackOutcome)outcome;
@end

@interface TLPlayer : UIView <TLListeningDelegate> {
    MPMoviePlayerController *movie;
    TLListening *listening;
    TLAudioCache *cache;
    BOOL idleChanged, oldIdle;
    UIImageView *audioArt;
    BOOL wantsPlayback, resumeInBackground, suspended, wasFullscreen, customFullscreen;
    NSTimeInterval position;
    TLProxy *proxy;
    TLStream *stream;
    NSString *videoID, *lastStats, *lastError;
    id<TLPlayerDelegate> delegate;
    UIView *controls, *home;
    UIView *tap;
    UIButton *playButton, *expand;
    UISlider *slider;
    UILabel *timeLabel, *stats, *jumpLabel;
    NSTimer *timer;
    CGRect smallFrame;
    BOOL inlinePlayer, seeking, fullscreen, ready, audioActive, buffering;
    BOOL suppressControls, checkingRotation, restoringPause;
    BOOL away, warmingAudio, audioPrimed, preparingVideo;
    BOOL interruptedMovie, pausedInBackground;
    NSTimeInterval rotationPosition, handoffSeekStarted, pauseRequestedAt;
    NSTimeInterval lastPosition, pendingPosition, jumpOrigin, jumpTarget, lastJump;
    int jumpDirection;
    BOOL recheckedPosition;
    BOOL lastAudioPaused;
    UIImage *publishedImage;
    id artwork;
    NSTimeInterval started;
}
- (BOOL)start:(TLStream *)source video:(NSString *)video position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target;
- (BOOL)startAudio:(TLStream *)source video:(NSString *)video image:(UIImage *)image position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target;
- (BOOL)audioOnly;
- (double)playbackPosition;
- (double)lastAudioPosition;
- (BOOL)wasAudioPaused;
- (void)discardCache;
- (BOOL)cachedAudio;
- (void)setAudioImage:(UIImage *)image;
- (void)stop;
- (void)clearConnections;
- (void)showStats;
- (BOOL)statsVisible;
- (BOOL)playing;
- (BOOL)buffering;
- (void)togglePlay;
- (void)publishPlayback;
- (void)clearPlaybackInfo;
- (void)willResignActive;
- (void)enterBackground;
- (void)becomeActive;
- (void)collapse;
- (void)refreshInlineFrame:(CGRect)frame;
- (void)leaveInline;
- (void)returnToInline;
- (void)willRotate;
- (void)didRotate;
- (BOOL)usingSystemFullscreen;
@end
