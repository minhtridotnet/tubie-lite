#import "ConnectionPool.h"

@implementation TLConnectionPool
- (id)init {
    if ((self = [super init])) idle = [[NSMutableArray alloc] initWithCapacity:2];
    return self;
}

- (void)dealloc {
    [idle release];
    [super dealloc];
}

- (id)take:(NSURL *)target {
    @synchronized(self) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        for (NSInteger i = (NSInteger)[idle count]-1; i >= 0; i--) {
            NSArray *entry = [idle objectAtIndex:i];
            if (now - [[entry objectAtIndex:0] doubleValue] > 10) {
                [idle removeObjectAtIndex:i];
                continue;
            }
            id<TLConnection> connection = [entry objectAtIndex:1];
            if (![[[connection url] host] isEqualToString:[target host]]) continue;
            if (![connection stillOpen]) {
                [idle removeObjectAtIndex:i];
                continue;
            }
            [connection retain];
            [idle removeObjectAtIndex:i];
            return connection;
        }
    }
    return nil;
}

- (void)put:(id<TLConnection>)connection {
    @synchronized(self) {
        if (closed || ![connection canReuse]) return;
        if ([idle count] == 2) [idle removeObjectAtIndex:0];
        NSNumber *time = [NSNumber numberWithDouble:[NSDate timeIntervalSinceReferenceDate]];
        [idle addObject:[NSArray arrayWithObjects:time, connection, nil]];
    }
}

- (void)clear {
    @synchronized(self) { [idle removeAllObjects]; }
}

- (void)close {
    @synchronized(self) {
        closed = YES;
        [idle removeAllObjects];
    }
}
@end
