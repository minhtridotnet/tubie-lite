#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import "Proxy.h"

@protocol TLPlayerDelegate <NSObject>
- (void)playbackEnded:(BOOL)error;
@end

@interface TLPlayer : UIView {
    MPMoviePlayerController *movie;
    TLProxy *proxy;
    TLStream *stream;
    NSString *videoID, *lastStats;
    id<TLPlayerDelegate> delegate;
    UIView *controls, *home;
    UIButton *playButton, *expand;
    UISlider *slider;
    UILabel *timeLabel, *stats;
    NSTimer *timer;
    CGRect smallFrame;
    BOOL inlinePlayer, seeking, fullscreen;
}
- (BOOL)start:(TLStream *)source video:(NSString *)video delegate:(id<TLPlayerDelegate>)target;
- (void)stop;
- (void)showStats;
@end
