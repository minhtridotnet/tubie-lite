#import "Refresh.h"
#include <math.h>

static const CGFloat refreshHeight = 60;

@interface TLRefreshArrow : UIView
@end

@implementation TLRefreshArrow
- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    [[UIColor grayColor] setStroke];
    CGContextSetLineWidth(context, 2);
    CGContextMoveToPoint(context, 10, 1);
    CGContextAddLineToPoint(context, 10, 23);
    CGContextMoveToPoint(context, 2, 15);
    CGContextAddLineToPoint(context, 10, 23);
    CGContextAddLineToPoint(context, 18, 15);
    CGContextStrokePath(context);
}
@end

@implementation TLRefreshHeader
@synthesize refreshing;

- (id)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        self.userInteractionEnabled = NO;
        label = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        label.backgroundColor = [UIColor clearColor];
        label.font = [UIFont boldSystemFontOfSize:14];
        label.textColor = [UIColor grayColor];
        label.text = @"Pull down to refresh";
        [self addSubview:label];
        arrow = [[[TLRefreshArrow alloc] initWithFrame:CGRectMake(0, 0, 20, 24)] autorelease];
        arrow.backgroundColor = [UIColor clearColor];
        [self addSubview:arrow];
        spinner = [[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
        spinner.hidesWhenStopped = YES;
        [self addSubview:spinner];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = ceil([label.text sizeWithFont:label.font].width);
    CGFloat left = floor((self.bounds.size.width-width-30)/2);
    arrow.center = spinner.center = CGPointMake(left+10, refreshHeight/2);
    label.frame = CGRectMake(left+30, 0, width, refreshHeight);
}

- (void)track:(UIScrollView *)scroll {
    if (refreshing) return;
    CGFloat top = scroll.contentInset.top;
    self.frame = CGRectMake(0, -top-refreshHeight, scroll.bounds.size.width, refreshHeight);
    BOOL shouldRelease = scroll.dragging && -scroll.contentOffset.y-top >= refreshHeight;
    if (shouldRelease == armed) return;
    armed = shouldRelease;
    arrow.transform = armed ? CGAffineTransformMakeRotation(3.14159265) : CGAffineTransformIdentity;
    label.text = armed ? @"Release to refresh" : @"Pull down to refresh";
    [self setNeedsLayout];
}

- (BOOL)begin:(UIScrollView *)scroll {
    if (refreshing || -scroll.contentOffset.y-scroll.contentInset.top < refreshHeight) return NO;
    refreshing = YES;
    armed = NO;
    arrow.hidden = YES;
    [spinner startAnimating];
    label.text = @"Refreshing...";
    [self setNeedsLayout];
    UIEdgeInsets inset = scroll.contentInset;
    originalTop = inset.top;
    inset.top += refreshHeight;
    [UIView beginAnimations:nil context:nil];
    [UIView setAnimationDuration:0.2];
    scroll.contentInset = inset;
    [scroll setContentOffset:CGPointMake(scroll.contentOffset.x, -inset.top) animated:NO];
    [UIView commitAnimations];
    return YES;
}

- (void)finish:(UIScrollView *)scroll {
    if (!refreshing) return;
    UIEdgeInsets inset = scroll.contentInset;
    inset.top = originalTop;
    [UIView beginAnimations:nil context:nil];
    [UIView setAnimationDuration:0.2];
    scroll.contentInset = inset;
    if (scroll.contentOffset.y < -originalTop)
        [scroll setContentOffset:CGPointMake(scroll.contentOffset.x, -originalTop) animated:NO];
    [UIView commitAnimations];
    refreshing = NO;
    [spinner stopAnimating];
    arrow.hidden = NO;
    arrow.transform = CGAffineTransformIdentity;
    label.text = @"Pull down to refresh";
    [self setNeedsLayout];
    [self track:scroll];
}
@end
