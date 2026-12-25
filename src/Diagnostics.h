#import <Foundation/Foundation.h>

NSString *TLLogPath(void);
void TLLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void TLWriteLogEntry(NSString *path, NSString *message);
long TLMillisSince(NSTimeInterval start);
