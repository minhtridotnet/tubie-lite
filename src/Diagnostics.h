#import <Foundation/Foundation.h>

NSString *TLLogPath(void);
// Start at -1 for the newest page. Zero means there are no older entries.
NSString *TLReadLogPage(NSString *path, long long *before);
void TLLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void TLImportantLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *TLExceptionSummary(NSException *exception);
enum { TLLogImportant, TLLogFull, TLLogOff };
BOOL TLLogEnabled(BOOL important);
BOOL TLClearLogs(NSString *path);
void TLWriteLogEntry(NSString *path, NSString *message);
long TLMillisSince(NSTimeInterval start);
