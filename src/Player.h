#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import "Proxy.h"

typedef enum { TLPlayIcon, TLPauseIcon, TLExpandIcon, TLCollapseIcon, TLCloseIcon } TLControlIcon;
UIImage *TLPlaybackIcon(TLControlIcon icon);
BOOL TLBackgroundSupported(void);
BOOL TLBackgroundEnabled(void);

@protocol TLPlayerDelegate <NSObject>
- (void)playbackReady;
- (void)playbackStateChanged;
- (UIView *)playerHost;
- (void)playbackEnded:(TLPlaybackOutcome)outcome;
@end

@interface TLPlayer : UIView {
    MPMoviePlayerController *movie, *audioMovie;
    BOOL wantsPlayback, resumeInBackground, suspended, wasFullscreen, customFullscreen;
    NSTimeInterval position;
    TLProxy *proxy;
    TLStream *stream;
    NSString *videoID, *lastStats, *lastError;
    id<TLPlayerDelegate> delegate;
    UIView *controls, *home;
    UIButton *tap;
    UIButton *playButton, *expand, *back, *forward;
    UISlider *slider;
    UILabel *timeLabel, *stats;
    NSTimer *timer;
    CGRect smallFrame;
    BOOL inlinePlayer, seeking, fullscreen, ready, audioActive;
    NSTimeInterval started;
}
- (BOOL)start:(TLStream *)source video:(NSString *)video delegate:(id<TLPlayerDelegate>)target;
- (void)stop;
- (void)clearConnections;
- (void)showStats;
- (BOOL)statsVisible;
- (BOOL)playing;
- (void)togglePlay;
- (void)willResignActive;
- (void)enterBackground;
- (void)becomeActive;
- (void)collapse;
- (void)refreshInlineFrame:(CGRect)frame;
- (BOOL)usingSystemFullscreen;
@end
