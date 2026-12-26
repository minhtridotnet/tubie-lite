#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import "Proxy.h"

@protocol TLPlayerDelegate <NSObject>
- (void)playbackReady;
- (void)restorePortrait;
- (float)loadingProgress;
- (void)playbackEnded:(TLPlaybackOutcome)outcome;
@end

@interface TLPlayer : UIView {
    MPMoviePlayerController *movie;
    TLProxy *proxy;
    TLStream *stream;
    NSString *videoID, *lastStats;
    id<TLPlayerDelegate> delegate;
    UIView *controls, *home;
    UIButton *tap;
    UIButton *playButton, *expand, *back, *forward;
    UISlider *slider;
    UILabel *timeLabel, *stats;
    NSTimer *timer, *loadingTimer;
    UIView *loadingBar;
    UIProgressView *progressBar;
    UIActivityIndicatorView *activity;
    BOOL shortVideo;
    CGRect smallFrame;
    BOOL inlinePlayer, seeking, fullscreen, ready, audioActive;
    NSTimeInterval started;
}
- (BOOL)start:(TLStream *)source video:(NSString *)video shortVideo:(BOOL)shortForm delegate:(id<TLPlayerDelegate>)target;
- (BOOL)publish:(TLStream *)source;
- (void)stop;
- (void)clearConnections;
- (void)showStats;
- (BOOL)usingSystemFullscreen;
@end
