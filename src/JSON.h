#import <Foundation/Foundation.h>

// A token indexes the original UTF-8 buffer. Zero denotes a missing value.
@interface TLJSON : NSObject {
    NSData *data;
    struct TLToken *tokens;
    int count;
}
+ (TLJSON *)parse:(NSData *)bytes;
- (int)field:(NSString *)key in:(int)object;
- (int)first:(int)container;
- (int)next:(int)token;
- (int)find:(NSString *)key in:(int)container;
- (NSString *)string:(int)token;
- (NSString *)text:(int)token;
@end
