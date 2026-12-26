#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import "Proxy.h"

@protocol TLPlayerDelegate <NSObject>
- (void)playbackReady;
- (void)restoreStatusBar;
- (UIImage *)loadingThumbnail;
- (NSString *)loadingTitle;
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
    UIView *loadingView;
    UIImageView *loadingImage;
    UILabel *loadingLabel;
    UIActivityIndicatorView *activity;
    UIButton *cancelButton;
    UIProgressView *pausedProgress;
    CGRect smallFrame;
    BOOL inlinePlayer, seeking, fullscreen, ready, audioActive;
    NSTimeInterval started;
}
- (BOOL)start:(TLStream *)source video:(NSString *)video delegate:(id<TLPlayerDelegate>)target;
- (void)showLoadingForDelegate:(id<TLPlayerDelegate>)target;
- (BOOL)publish:(TLStream *)source;
- (void)stop;
- (void)clearConnections;
- (void)showStats;
- (BOOL)usingSystemFullscreen;
@end
