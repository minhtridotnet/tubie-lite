#import "HTTP.h"
#import "Diagnostics.h"
#include <pthread.h>
#include <errno.h>
#include <psa/crypto.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <stdlib.h>
#include <string.h>

static mbedtls_x509_crt roots;
static pthread_once_t initializeTLS = PTHREAD_ONCE_INIT;
static BOOL ready;
static NSUInteger rootCount;
static TLConnectionPool *idleConnections;

static void loadRoots(void) {
    mbedtls_x509_crt_init(&roots);
    if (psa_crypto_init() != 0) {
        TLImportantLog(@"TLS initialization failed");
        return;
    }
    NSString *path = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
    NSMutableData *pem = [NSMutableData dataWithContentsOfFile:path];
    [pem appendBytes:"" length:1];
    if (mbedtls_x509_crt_parse(&roots, [pem bytes], [pem length]) >= 0) {
        for (mbedtls_x509_crt *cert = &roots; cert && cert->raw.len; cert = cert->next) rootCount++;
    }
    ready = rootCount > 0;
    if (!ready) TLImportantLog(@"TLS trust store unavailable");
}

@implementation TLHTTP
@synthesize status, headers, url;

+ (NSUInteger)rootCertificateCount {
    pthread_once(&initializeTLS, loadRoots);
    return rootCount;
}

- (id)init {
    if ((self = [super init])) {
        mbedtls_net_init(&socket);
        mbedtls_ssl_init(&ssl);
        mbedtls_ssl_config_init(&config);
        mbedtls_ctr_drbg_init(&random);
        mbedtls_entropy_init(&entropy);
    }
    return self;
}

- (void)dealloc {
    mbedtls_net_free(&socket);
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&config);
    mbedtls_ctr_drbg_free(&random);
    mbedtls_entropy_free(&entropy);
    [headers release];
    [url release];
    [super dealloc];
}

- (BOOL)connect {
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    pthread_once(&initializeTLS, loadRoots);
    if (!ready || ![[url scheme] isEqualToString:@"https"] || ![[url host] length] ||
        [url user] || ([url port] && [[url port] intValue] != 443)) return NO;
    const char *host = [[url host] UTF8String];
    if (mbedtls_ctr_drbg_seed(&random, mbedtls_entropy_func, &entropy, NULL, 0) ||
        mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                    MBEDTLS_SSL_PRESET_DEFAULT)) return NO;
    mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_REQUIRED);
    mbedtls_ssl_conf_ca_chain(&config, &roots, NULL);
    mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &random);
    mbedtls_ssl_conf_read_timeout(&config, 15000);
    if (mbedtls_ssl_setup(&ssl, &config) || mbedtls_ssl_set_hostname(&ssl, host)) return NO;
    int error = mbedtls_net_connect(&socket, host, "443", MBEDTLS_NET_PROTO_TCP);
    if (error) {
        TLImportantLog(@"TCP failed code=%d elapsed=%ldms", error, TLMillisSince(start));
        return NO;
    }
    long tcp = TLMillisSince(start);
    int enabled = 1;
    struct timeval timeout = { 15, 0 };
    setsockopt(socket.fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    setsockopt(socket.fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    mbedtls_ssl_set_bio(&ssl, &socket, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);
    error = mbedtls_ssl_handshake(&ssl);
    if (error) TLImportantLog(@"TLS handshake failed code=%d verify=%u", error, (unsigned)mbedtls_ssl_get_verify_result(&ssl));
    TLLog(@"connect tcp=%ldms tls=%ldms code=%d verify=%u", tcp, TLMillisSince(start)-tcp,
          error, (unsigned)mbedtls_ssl_get_verify_result(&ssl));
    return error == 0;
}

- (BOOL)write:(NSData *)data {
    NSUInteger offset = 0;
    while (offset < [data length]) {
        int n = mbedtls_ssl_write(&ssl, (const unsigned char *)[data bytes] + offset, [data length] - offset);
        if (n <= 0) {
            TLImportantLog(@"TLS write failed code=%d", n);
            return NO;
        }
        offset += n;
    }
    return YES;
}

- (int)fill {
    if (cursor < available) return available - cursor;
    cursor = 0;
    available = mbedtls_ssl_read(&ssl, buffer, sizeof(buffer));
    if (available == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) available = 0;
    if (available < 0) TLImportantLog(@"TLS read failed code=%d", available);
    return available;
}

- (NSString *)line {
    NSMutableData *line = [NSMutableData data];
    while ([line length] < 8192 && [self fill] > 0) {
        unsigned char *start = buffer + cursor;
        unsigned char *end = memchr(start, '\n', available - cursor);
        int length = end ? (int)(end - start) : available - cursor;
        [line appendBytes:start length:length];
        cursor += length;
        if (end) {
            cursor++;
            if ([line length] && ((const char *)[line bytes])[[line length]-1] == '\r')
                [line setLength:[line length]-1];
            return [[[NSString alloc] initWithData:line encoding:NSISOLatin1StringEncoding] autorelease];
        }
    }
    return nil;
}

- (BOOL)request:(NSString *)method fields:(NSDictionary *)fields body:(NSData *)body {
    NSString *absolute = [url absoluteString];
    if ([absolute length] < 8 || [absolute rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) return NO;
    NSRange slash = [absolute rangeOfString:@"/" options:0 range:NSMakeRange(8, [absolute length]-8)];
    NSString *path = slash.location == NSNotFound ? @"/" : [absolute substringFromIndex:slash.location];
    NSMutableString *head = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nConnection: %@\r\nAccept-Encoding: identity\r\n", method, path, [url host], keepAlive ? @"keep-alive" : @"close"];
    for (NSString *key in fields) {
        NSString *value = [fields objectForKey:key];
        if ([value rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) return NO;
        [head appendFormat:@"%@: %@\r\n", key, value];
    }
    if (body) [head appendFormat:@"Content-Type: application/json\r\nContent-Length: %lu\r\n", (unsigned long)[body length]];
    [head appendString:@"\r\n"];
    if (![self write:[head dataUsingEncoding:NSUTF8StringEncoding]] || ![self write:body]) return NO;
    NSString *line = [self line];
    if (![line hasPrefix:@"HTTP/1."] || [line length] < 12) return NO;
    keepAlive = keepAlive && [line hasPrefix:@"HTTP/1.1"];
    status = [[line substringFromIndex:9] intValue];
    NSMutableDictionary *response = [NSMutableDictionary dictionary];
    for (int i = 0; i < 100; i++) {
        line = [self line];
        if (!line) return NO;
        if (![line length]) {
            headers = [response retain];
            chunked = [[[headers objectForKey:@"transfer-encoding"] lowercaseString] isEqualToString:@"chunked"];
            NSString *size = [headers objectForKey:@"content-length"];
            if (size && !chunked) {
                const char *start = [size UTF8String];
                char *end;
                remaining = strtoll(start, &end, 10);
                if (end == start || *end || remaining < 0) return NO;
            } else remaining = -1;
            NSString *connection = [[headers objectForKey:@"connection"] lowercaseString];
            if ((!chunked && remaining < 0) || (connection && [connection rangeOfString:@"close"].location != NSNotFound))
                keepAlive = NO;
            if (chunked) [response removeObjectForKey:@"content-length"];
            return YES;
        }
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) return NO;
        NSString *key = [[line substringToIndex:colon.location] lowercaseString];
        NSString *value = [[line substringFromIndex:colon.location+1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        [response setObject:value forKey:key];
    }
    return NO;
}

+ (TLHTTP *)open:(NSURL *)target method:(NSString *)method headers:(NSDictionary *)fields body:(NSData *)body {
    for (int i = 0; i < 5 && target; i++) {
        TLHTTP *http = [[self alloc] init];
        http->url = [[target absoluteURL] retain];
        NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
        if (![http connect] || ![http request:method fields:fields body:body]) {
            TLImportantLog(@"HTTP %@ failed elapsed=%ldms", method, TLMillisSince(start));
            [http release];
            return nil;
        }
        TLLog(@"HTTP %@ status=%d headers=%ldms", method, http->status, TLMillisSince(start));
        NSString *location = [http->headers objectForKey:@"location"];
        if (http->status < 300 || http->status >= 400 || !location || body) return [http autorelease];
        target = [[NSURL URLWithString:location relativeToURL:target] absoluteURL];
        [http release];
    }
    return nil;
}

+ (TLConnectionPool *)sharedPool {
    @synchronized(self) {
        if (!idleConnections) idleConnections = [[TLConnectionPool alloc] init];
        return idleConnections;
    }
}

+ (void)clearIdleConnections {
    [[self sharedPool] clear];
}

- (BOOL)canReuse {
    return keepAlive && !remaining && cursor == available && !mbedtls_ssl_get_bytes_avail(&ssl);
}

- (BOOL)stillOpen {
    // An idle TLS socket should have no data waiting. Discard peer shutdowns and unread records.
    char byte;
    return recv(socket.fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) < 0 && (errno == EAGAIN || errno == EWOULDBLOCK);
}

- (void)recycle:(TLConnectionPool *)pool {
    [pool put:self];
}

+ (TLHTTP *)pooledRequest:(NSURL *)target fields:(NSDictionary *)fields body:(NSData *)body
                     pool:(TLConnectionPool *)pool segment:(BOOL)segment {
    NSString *method = body ? @"POST" : @"GET";
    TLHTTP *http = [pool take:target];
    BOOL reused = http != nil;
    for (;;) {
        NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
        if (!http) http = [[self alloc] init];
        [http->url release];
        http->url = [target retain];
        [http->headers release];
        http->headers = nil;
        http->status = 0;
        http->remaining = http->chunk = 0;
        http->chunked = NO;
        http->keepAlive = YES;
        BOOL received = (reused || [http connect]) && [http request:method fields:fields body:body];
        if (received && segment && reused && (http.status == 200 || http.status == 206))
            received = [http fill] > 0;
        TLLog(@"HTTP %@ status=%d reused=%d headers=%ldms", method, http->status, reused, TLMillisSince(start));
        if (received) return [http autorelease];
        [http release];
        if (!reused) return nil;
        TLLog(@"HTTP stale connection, retrying");
        http = nil;
        reused = NO;
    }
}

+ (TLHTTP *)segment:(NSURL *)target headers:(NSDictionary *)fields pool:(TLConnectionPool *)pool {
    if (![[target scheme] isEqualToString:@"https"] || [target user] || [target port] ||
        ![[[target host] lowercaseString] hasSuffix:@".googlevideo.com"])
        return [self open:target method:@"GET" headers:fields body:nil];
    TLHTTP *http = [self pooledRequest:target fields:fields body:nil pool:pool segment:YES];
    if (http.status >= 300 && http.status < 400) {
        NSString *location = [http.headers objectForKey:@"location"];
        if (!location) return nil;
        NSURL *next = [[NSURL URLWithString:location relativeToURL:target] absoluteURL];
        return [self open:next method:@"GET" headers:fields body:nil];
    }
    return http;
}

+ (NSData *)fetch:(NSURL *)target headers:(NSDictionary *)fields body:(NSData *)body limit:(NSUInteger)limit {
    // API and thumbnail requests share a pool separate from media sessions.
    NSString *host = [target host];
    if (![[target scheme] isEqualToString:@"https"] || [target user] || [target port] ||
        (![host isEqualToString:@"www.youtube.com"] && ![host isEqualToString:@"i.ytimg.com"]))
        return [[self open:target method:body ? @"POST" : @"GET" headers:fields body:body] dataWithLimit:limit];
    TLConnectionPool *pool = [self sharedPool];
    TLHTTP *http = [self pooledRequest:target fields:fields body:body pool:pool segment:NO];
    NSData *data = [http dataWithLimit:limit];
    if (data) [http recycle:pool];
    return data;
}

- (int)read:(void *)bytes length:(int)length {
    if (!remaining) return 0;
    if (chunked && !chunk) {
        NSString *line = [self line];
        if (!line) return -1;
        const char *start = [line UTF8String];
        char *end;
        chunk = strtoll(start, &end, 16);
        if (end == start || chunk < 0 || (*end && *end != ';')) return -1;
        if (!chunk) {
            // Consume the entire trailer before this connection can serve another response.
            for (int i = 0; i < 32; i++) {
                NSString *trailer = [self line];
                if (!trailer) return -1;
                if (![trailer length]) {
                    remaining = 0;
                    return 0;
                }
            }
            return -1;
        }
    }
    int n = [self fill];
    if (n <= 0) return remaining > 0 || chunked ? -1 : n;
    n = MIN(n, length);
    if (remaining > 0 && remaining < n) n = (int)remaining;
    if (chunked && chunk < n) n = (int)chunk;
    memcpy(bytes, buffer + cursor, n);
    cursor += n;
    if (remaining > 0) remaining -= n;
    if (chunked) {
        chunk -= n;
        if (!chunk && ![[self line] isEqualToString:@""]) return -1;
    }
    return n;
}

- (NSData *)dataWithLimit:(NSUInteger)limit {
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    if (status != 200 || remaining > (long long)limit) {
        TLImportantLog(@"HTTP body skipped status=%d size=%lld", status, remaining);
        return nil;
    }
    NSMutableData *body = [NSMutableData data];
    unsigned char bytes[4096];
    int n;
    while ((n = [self read:bytes length:sizeof(bytes)]) > 0) {
        if ([body length] + n > limit) {
            TLImportantLog(@"HTTP body exceeds limit=%lu", (unsigned long)limit);
            return nil;
        }
        [body appendBytes:bytes length:n];
    }
    TLLog(@"HTTP body bytes=%lu elapsed=%ldms result=%d", (unsigned long)[body length], TLMillisSince(start), n);
    return n < 0 ? nil : body;
}
@end
