#import "JSON.h"
#include <stdlib.h>
#include <string.h>

typedef struct TLToken {
    int start, end, after, parent;
    char type;
} TLToken;

typedef struct {
    const unsigned char *bytes;
    int length, pos, count, capacity;
    TLToken *tokens;
} Reader;

static int peek(Reader *r) {
    while (r->pos < r->length && strchr(" \t\r\n", r->bytes[r->pos]) && r->bytes[r->pos])
        r->pos++;
    return r->pos < r->length ? r->bytes[r->pos] : -1;
}

static int hexDigit(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

static BOOL readString(Reader *r) {
    while (r->pos < r->length) {
        int c = r->bytes[r->pos++];
        if (c == '"') return YES;
        if (c < 32) return NO;
        if (c != '\\') continue;
        if (r->pos == r->length) return NO;
        c = r->bytes[r->pos++];
        if (c == 'u') {
            for (int i = 0; i < 4; i++)
                if (r->pos == r->length || hexDigit(r->bytes[r->pos++]) < 0) return NO;
        } else if (!c || !strchr("\"\\/bfnrt", c)) return NO;
    }
    return NO;
}

static BOOL readValue(Reader *r, int depth, int parent) {
    int c = peek(r);
    if (depth > 96 || c <= 0 || r->count >= 160000) return NO;
    // Index zero is reserved, so the first token starts at 1 with no storage.
    if (r->count >= r->capacity) {
        int capacity = r->capacity ? r->capacity * 2 : 256;
        TLToken *storage = realloc(r->tokens, capacity * sizeof(TLToken));
        if (!storage) return NO;
        r->tokens = storage;
        r->capacity = capacity;
    }
    int index = r->count++;
    r->tokens[index].parent = parent;
    r->tokens[index].type = c;
    r->tokens[index].start = r->pos++;
    if (c == '"') {
        if (!readString(r)) return NO;
    } else if (c == '[' || c == '{') {
        int close = c == '[' ? ']' : '}';
        if (peek(r) != close) {
            for (;;) {
                if (c == '{') {
                    if (peek(r) != '"' || !readValue(r, depth + 1, index) || peek(r) != ':') return NO;
                    r->pos++;
                }
                if (!readValue(r, depth + 1, index)) return NO;
                if (peek(r) == close) break;
                if (peek(r) != ',') return NO;
                r->pos++;
            }
        }
        r->pos++;
    } else {
        if (!strchr("-0123456789tfn", c)) return NO;
        while (r->pos < r->length && r->bytes[r->pos] &&
               strchr("0123456789+-eE.truefalsn", r->bytes[r->pos])) r->pos++;
    }
    r->tokens[index].end = r->pos;
    r->tokens[index].after = r->count;
    return YES;
}

@implementation TLJSON
+ (TLJSON *)parse:(NSData *)bytes {
    if (![bytes length] || [bytes length] > 4 * 1024 * 1024) return nil;
    Reader reader = { [bytes bytes], (int)[bytes length], 0, 1, 0, NULL };
    if (!readValue(&reader, 0, 0) || peek(&reader) != -1) {
        free(reader.tokens);
        return nil;
    }
    TLJSON *json = [[[self alloc] init] autorelease];
    json->tokens = reader.tokens;
    json->count = reader.count;
    json->data = [bytes retain];
    return json;
}

- (void)dealloc {
    free(tokens);
    [data release];
    [super dealloc];
}

- (int)first:(int)i {
    return i > 0 && i + 1 < tokens[i].after ? i + 1 : 0;
}

- (int)next:(int)i {
    if (!i || tokens[i].after >= count) return 0;
    int n = tokens[i].after;
    return tokens[n].parent == tokens[i].parent ? n : 0;
}

// Walk siblings within the parent's subtree, skipping nested values.
- (int)field:(NSString *)key in:(int)i {
    if (!i || tokens[i].type != '{') return 0;
    const char *name = [key UTF8String];
    int length = (int)strlen(name);
    for (int k = i + 1; k < tokens[i].after; k = tokens[k + 1].after) {
        if (tokens[k].end - tokens[k].start == length + 2 &&
            !memcmp((const char *)[data bytes] + tokens[k].start + 1, name, length)) return k + 1;
    }
    return 0;
}

- (int)find:(NSString *)key in:(int)i {
    if (!i) return 0;
    for (int k = i; k < tokens[i].after; k++) {
        if (tokens[k].type != '{') continue;
        int value = [self field:key in:k];
        if (value) return value;
    }
    return 0;
}

- (NSString *)string:(int)i {
    if (!i || tokens[i].type == '{' || tokens[i].type == '[' || tokens[i].type == 'n') return nil;
    BOOL quoted = tokens[i].type == '"';
    const char *p = (const char *)[data bytes] + tokens[i].start + quoted;
    int length = tokens[i].end - tokens[i].start - 2 * quoted;
    if (!quoted || !memchr(p, '\\', length))
        return [[[NSString alloc] initWithBytes:p length:length encoding:NSUTF8StringEncoding] autorelease];
    NSMutableData *decoded = [NSMutableData dataWithCapacity:length];
    for (int k = 0; k < length; k++) {
        char c = p[k];
        if (c == '\\') {
            c = p[++k];
            if (c == 'u') {
                unsigned code = 0;
                for (int n = 0; n < 4; n++) code = code * 16 + hexDigit(p[++k]);
                if (code >= 0xd800 && code <= 0xdbff && k + 6 < length && p[k+1] == '\\' && p[k+2] == 'u') {
                    unsigned low = 0;
                    for (int n = 3; n <= 6; n++) low = low * 16 + hexDigit(p[k+n]);
                    if (low >= 0xdc00 && low <= 0xdfff) {
                        code = 0x10000 + (code - 0xd800) * 1024 + low - 0xdc00;
                        k += 6;
                    }
                }
                if (code >= 0xd800 && code <= 0xdfff) code = 0xfffd;
                unsigned char utf[4];
                int size = code < 128 ? 1 : code < 2048 ? 2 : code < 65536 ? 3 : 4;
                for (int n = size - 1; n > 0; n--) {
                    utf[n] = 128 | (code & 63);
                    code >>= 6;
                }
                utf[0] = code | (size == 1 ? 0 : size == 2 ? 192 : size == 3 ? 224 : 240);
                [decoded appendBytes:utf length:size];
                continue;
            }
            const char *escapes = "bfnrt";
            const char *match = strchr(escapes, c);
            if (match) c = "\b\f\n\r\t"[match - escapes];
        }
        [decoded appendBytes:&c length:1];
    }
    return [[[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding] autorelease];
}

- (NSString *)text:(int)i {
    NSString *value = [self string:i];
    if (!value) value = [self string:[self field:@"simpleText" in:i]];
    if (!value) value = [self string:[self field:@"content" in:i]];
    if (value) return value;
    NSMutableString *text = [NSMutableString string];
    for (int run = [self first:[self field:@"runs" in:i]]; run; run = [self next:run]) {
        NSString *part = [self string:[self field:@"text" in:run]];
        if (part) [text appendString:part];
    }
    return text;
}
@end
