#import "Diagnostics.h"
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <time.h>
#include <sys/time.h>

NSString *TLLogPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/TubieLite.log"];
}

NSString *TLReadLogPage(NSString *path, long long *before) {
    NSMutableData *data = nil;
    long long start = 0;
    @synchronized([NSFileManager class]) {
        int fd = open([path fileSystemRepresentation], O_RDONLY);
        if (fd < 0) return nil;
        off_t end = lseek(fd, 0, SEEK_END);
        if (end < 0) {
            close(fd);
            return nil;
        }
        if (*before >= 0 && *before <= end) end = *before;
        start = MAX(0LL, end - 32768);
        data = [NSMutableData dataWithLength:(NSUInteger)(end-start)];
        ssize_t count = pread(fd, [data mutableBytes], [data length], (off_t)start);
        close(fd);
        if (count != end-start) return nil;
    }
    const unsigned char *bytes = [data bytes];
    NSUInteger first = 0;
    if (start) {
        // Leave the incomplete first line for the next page, including its newline.
        while (first < [data length] && bytes[first] != '\n') first++;
        if (first == [data length]) return nil;
        first++;
    }
    *before = start + first;
    NSMutableString *output = [NSMutableString string];
    NSUInteger end = [data length];
    while (end > first) {
        NSUInteger pos = end-1;
        while (pos > first && bytes[pos-1] != '\n') pos--;
        NSString *line = [[NSString alloc] initWithBytes:bytes+pos length:end-pos encoding:NSUTF8StringEncoding];
        if (line) [output appendString:line];
        [line release];
        end = pos;
    }
    return output;
}

long TLMillisSince(NSTimeInterval start) {
    return (long)(([NSDate timeIntervalSinceReferenceDate] - start) * 1000);
}

void TLWriteLogEntry(NSString *path, NSString *message) {
    // Callers log structured fields only. Drop accidental URLs and credentials wholesale.
    NSString *lower = [message lowercaseString];
    if ([lower rangeOfString:@"://"].location != NSNotFound ||
        [lower rangeOfString:@"?"].location != NSNotFound ||
        [lower rangeOfString:@"visitor"].location != NSNotFound ||
        [lower rangeOfString:@"token"].location != NSNotFound ||
        [lower rangeOfString:@"authorization"].location != NSNotFound ||
        [lower rangeOfString:@"cookie"].location != NSNotFound ||
        [lower rangeOfString:@"/videoplayback"].location != NSNotFound ||
        [message rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound)
        message = @"[redacted]";
    if ([message length] > 512) message = [message substringToIndex:512];
    struct timeval now;
    gettimeofday(&now, NULL);
    struct tm utc;
    gmtime_r(&now.tv_sec, &utc);
    char date[24];
    strftime(date, sizeof(date), "%Y-%m-%dT%H:%M:%S", &utc);
    NSString *line = [NSString stringWithFormat:@"%s.%03ldZ %@\n", date, (long)now.tv_usec/1000, message];
    NSData *entry = [line dataUsingEncoding:NSUTF8StringEncoding];
    const char *name = [path fileSystemRepresentation];
    @synchronized([NSFileManager class]) {
        struct stat info;
        if (stat(name, &info) == 0 && info.st_size + [entry length] > 256 * 1024) {
            NSString *backup = [path stringByAppendingString:@".1"];
            if (rename(name, [backup fileSystemRepresentation]) != 0) return;
        }
        int fd = open(name, O_WRONLY | O_CREAT | O_APPEND, 0600);
        // Some rootful installs start without a Documents directory.
        if (fd < 0 && errno == ENOENT) {
            NSString *directory = [path stringByDeletingLastPathComponent];
            if (mkdir([directory fileSystemRepresentation], 0700) == 0 || errno == EEXIST)
                fd = open(name, O_WRONLY | O_CREAT | O_APPEND, 0600);
        }
        if (fd < 0) return;
        const unsigned char *data = [entry bytes];
        NSUInteger remaining = [entry length];
        while (remaining) {
            ssize_t n = write(fd, data, remaining);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            data += n;
            remaining -= n;
        }
        close(fd);
    }
}

BOOL TLClearLogs(NSString *path) {
    @synchronized([NSFileManager class]) {
        BOOL success = YES;
        for (NSString *name in [NSArray arrayWithObjects:path, [path stringByAppendingString:@".1"], nil])
            if (unlink([name fileSystemRepresentation]) && errno != ENOENT) success = NO;
        return success;
    }
}

NSString *TLExceptionSummary(NSException *exception) {
    // Reasons may contain user data. Keep only the receiver and selector.
    NSString *name = [exception name];
    NSString *reason = [exception reason];
    if (![reason length] || [reason rangeOfString:@"unrecognized selector"].location == NSNotFound ||
        !([reason hasPrefix:@"-["] || [reason hasPrefix:@"+["])) return name;
    NSRange end = [reason rangeOfString:@"]"];
    if (end.location == NSNotFound || end.location > 120) return name;
    NSString *method = [reason substringWithRange:NSMakeRange(2, end.location-2)];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_ :"];
    if ([method rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) return name;
    return [NSString stringWithFormat:@"%@ %@", name, [reason substringToIndex:end.location+1]];
}

BOOL TLLogEnabled(BOOL important) {
    NSInteger level = [[NSUserDefaults standardUserDefaults] integerForKey:@"LogLevel"];
    return level == TLLogFull || (important && level != TLLogOff);
}

static void writeMessage(BOOL important, NSString *format, va_list args) {
    if (!TLLogEnabled(important)) return;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *message = [[[NSString alloc] initWithFormat:format arguments:args] autorelease];
    @synchronized([NSFileManager class]) {
        if (TLLogEnabled(important)) TLWriteLogEntry(TLLogPath(), message);
    }
    [pool drain];
}

void TLLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    writeMessage(NO, format, args);
    va_end(args);
}

void TLImportantLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    writeMessage(YES, format, args);
    va_end(args);
}
