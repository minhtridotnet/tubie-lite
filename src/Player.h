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
- (void)playbackStateChanged;
- (UIView *)playerHost;
- (BOOL)allowFullscreen;
- (void)setCustomFullscreenActive:(BOOL)active;
- (void)playbackEnded:(TLPlaybackOutcome)outcome;
@end

@interface TLPlayer : UIView <TLListeningDelegate> {
    MPMoviePlayerController *movie, *audioMovie;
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
    UIButton *playButton, *expand, *back, *forward;
    UISlider *slider;
    UILabel *timeLabel, *stats;
    NSTimer *timer;
    CGRect smallFrame;
    BOOL inlinePlayer, seeking, fullscreen, ready, audioActive, buffering;
    NSTimeInterval started;
}
- (BOOL)start:(TLStream *)source video:(NSString *)video position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target;
- (BOOL)startAudio:(TLStream *)source video:(NSString *)video image:(UIImage *)image position:(double)seconds paused:(BOOL)paused delegate:(id<TLPlayerDelegate>)target;
- (BOOL)audioOnly;
- (double)playbackPosition;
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
- (void)willResignActive;
- (void)enterBackground;
- (void)becomeActive;
- (void)collapse;
- (void)refreshInlineFrame:(CGRect)frame;
- (BOOL)usingSystemFullscreen;
@end
