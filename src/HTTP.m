#import "HTTP.h"
#import "Diagnostics.h"
#import "YouTube.h"
#include <netdb.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <errno.h>
#include <psa/crypto.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <stdlib.h>
#include <string.h>

static mbedtls_x509_crt roots;
static pthread_once_t initializeTLS = PTHREAD_ONCE_INIT;
static BOOL cryptoReady;
static NSUInteger rootCount;
static TLConnectionPool *idleConnections;

static void loadRoots(void) {
    mbedtls_x509_crt_init(&roots);
    if (psa_crypto_init() != 0) {
        TLImportantLog(@"TLS initialization failed");
        return;
    }
    cryptoReady = YES;
    NSString *path = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
    NSMutableData *pem = [NSMutableData dataWithContentsOfFile:path];
    [pem appendBytes:"" length:1];
    if (pem && mbedtls_x509_crt_parse(&roots, [pem bytes], [pem length]) >= 0) {
        for (mbedtls_x509_crt *cert = &roots; cert && cert->raw.len; cert = cert->next) rootCount++;
    }
    if (!rootCount) TLImportantLog(@"TLS trust store unavailable");
}

static NSString * const JobKey = @"TubieLite.networkJob";

static TLJob *currentJob(void) {
    return [[[NSThread currentThread] threadDictionary] objectForKey:JobKey];
}

static int connectTCP(mbedtls_net_context *net, const char *host, BOOL plain, BOOL *timeout) {
    struct addrinfo hints = {0}, *addresses = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    if (getaddrinfo(host, plain ? "80" : "443", &hints, &addresses)) return MBEDTLS_ERR_NET_UNKNOWN_HOST;
    int result = MBEDTLS_ERR_NET_CONNECT_FAILED;
    TLJob *job = currentJob();
    for (struct addrinfo *addr = addresses; addr && ![job cancelled]; addr = addr->ai_next) {
        if (TLMillisSince(start) >= 8000) {
            *timeout = YES;
            break;
        }
        int fd = socket(addr->ai_family, addr->ai_socktype, addr->ai_protocol);
        if (fd < 0) continue;
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
            close(fd);
            continue;
        }
        int connected = connect(fd, addr->ai_addr, addr->ai_addrlen);
        if (connected < 0 && errno == EINPROGRESS) {
            struct pollfd watch = {fd, POLLOUT, 0};
            while (![job cancelled]) {
                long left = 8000 - TLMillisSince(start);
                if (left <= 0) {
                    *timeout = YES;
                    break;
                }
                int n = poll(&watch, 1, (int)MIN(left, 200L));
                if (!n || (n < 0 && errno == EINTR)) continue;
                int error = 0;
                socklen_t length = sizeof(error);
                if (n > 0 && !getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) && !error)
                    connected = 0;
                break;
            }
        }
        if (!connected && ![job cancelled] && !fcntl(fd, F_SETFL, flags)) {
            net->fd = fd;
            result = 0;
            break;
        }
        close(fd);
        if (*timeout) break;
    }
    freeaddrinfo(addresses);
    return result;
}

@interface TLHTTP ()
+ (TLHTTP *)open:(NSURL *)target method:(NSString *)method headers:(NSDictionary *)fields body:(NSData *)body retryTimeout:(BOOL)retry;
@end

@implementation TLHTTP
+ (void)setCurrentJob:(TLJob *)job {
    NSMutableDictionary *dictionary = [[NSThread currentThread] threadDictionary];
    if (job) [dictionary setObject:job forKey:JobKey];
    else [dictionary removeObjectForKey:JobKey];
}

@synthesize status, headers, url;

+ (BOOL)verifyCertificates {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"verifyTLS"];
}

+ (void)setVerifyCertificates:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"verifyTLS"];
    [self clearIdleConnections];
    TLImportantLog(@"TLS certificate verification=%d", enabled);
}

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
    BOOL plain = [[url scheme] isEqualToString:@"http"];
    verifyTLS = [TLHTTP verifyCertificates];
    if (!plain && (!cryptoReady || (verifyTLS && !rootCount) || ![[url scheme] isEqualToString:@"https"])) return NO;
    if (![[url host] length] ||
        [url user] || [url password] || ([url port] && [[url port] intValue] != (plain ? 80 : 443))) return NO;
    const char *host = [[url host] UTF8String];
    if (!plain) {
        if (mbedtls_ctr_drbg_seed(&random, mbedtls_entropy_func, &entropy, NULL, 0) ||
            mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                        MBEDTLS_SSL_PRESET_DEFAULT)) return NO;
        mbedtls_ssl_conf_authmode(&config, verifyTLS ? MBEDTLS_SSL_VERIFY_REQUIRED : MBEDTLS_SSL_VERIFY_NONE);
        if (verifyTLS) mbedtls_ssl_conf_ca_chain(&config, &roots, NULL);
        mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &random);
        mbedtls_ssl_conf_read_timeout(&config, 15000);
        if (mbedtls_ssl_setup(&ssl, &config) || mbedtls_ssl_set_hostname(&ssl, host)) return NO;
    }
    int error = connectTCP(&socket, host, plain, &timedOut);
    if (error) {
        TLImportantLog(@"TCP failed code=%d elapsed=%ldms", error, TLMillisSince(start));
        TLJob *job = currentJob();
        if (job.action == TLTestRepair || job.action == TLRepair)
            job.repairReport = [NSString stringWithFormat:@"Connection failed (%d)", error];
        return NO;
    }
    long tcp = TLMillisSince(start);
    int enabled = 1;
    struct timeval timeout = { 15, 0 };
    setsockopt(socket.fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    setsockopt(socket.fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    if (plain) {
        setsockopt(socket.fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        return YES;
    }
    mbedtls_ssl_set_bio(&ssl, &socket, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);
    error = mbedtls_ssl_handshake(&ssl);
    if (error) {
        unsigned verify = (unsigned)mbedtls_ssl_get_verify_result(&ssl);
        TLImportantLog(@"TLS handshake failed code=%d verify=%u", error, verify);
        TLJob *job = currentJob();
        if (job.action == TLTestRepair || job.action == TLRepair)
            job.repairReport = [NSString stringWithFormat:@"TLS failed (%d), certificate flags %u", error, verify];
    }
    TLLog(@"connect tcp=%ldms tls=%ldms code=%d verify=%u required=%d", tcp, TLMillisSince(start)-tcp,
          error, (unsigned)mbedtls_ssl_get_verify_result(&ssl), verifyTLS);
    return error == 0;
}

- (BOOL)write:(NSData *)data {
    NSUInteger offset = 0;
    while (offset < [data length]) {
        const unsigned char *bytes = (const unsigned char *)[data bytes] + offset;
        int n = [[url scheme] isEqualToString:@"http"] ? (int)send(socket.fd, bytes, [data length]-offset, 0) :
                mbedtls_ssl_write(&ssl, bytes, [data length]-offset);
        if (n <= 0) {
            TLImportantLog(@"TLS write failed code=%d", n);
            return NO;
        }
        offset += n;
    }
    return YES;
}

- (int)fill {
    if ([currentJob() cancelled]) return -1;
    if (cursor < available) return available - cursor;
    cursor = 0;
    available = [[url scheme] isEqualToString:@"http"] ? (int)recv(socket.fd, buffer, sizeof(buffer), 0) :
                mbedtls_ssl_read(&ssl, buffer, sizeof(buffer));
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
    NSUInteger start = [[url scheme] isEqualToString:@"http"] ? 7 : 8;
    NSRange slash = [absolute rangeOfString:@"/" options:0 range:NSMakeRange(start, [absolute length]-start)];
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
    return [self open:target method:method headers:fields body:body retryTimeout:NO];
}

+ (TLHTTP *)playlist:(NSURL *)target headers:(NSDictionary *)fields {
    return [self open:target method:@"GET" headers:fields body:nil retryTimeout:YES];
}

+ (TLHTTP *)open:(NSURL *)target method:(NSString *)method headers:(NSDictionary *)fields body:(NSData *)body retryTimeout:(BOOL)retry {
    for (int i = 0; i < 5 && target && ![currentJob() cancelled]; i++) {
        TLHTTP *http = [[self alloc] init];
        http->url = [[target absoluteURL] retain];
        NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
        if (![http connect] || ![http request:method fields:fields body:body]) {
            TLImportantLog(@"HTTP %@ failed elapsed=%ldms", method, TLMillisSince(start));
            BOOL again = retry && http->timedOut;
            [http release];
            if (again) {
                retry = NO;
                i--;
                continue;
            }
            return nil;
        }
        TLLog(@"HTTP %@ status=%d headers=%ldms", method, http->status, TLMillisSince(start));
        NSString *location = [http->headers objectForKey:@"location"];
        if (http->status < 300 || http->status >= 400 || !location || body) return [http autorelease];
        NSURL *next = [[NSURL URLWithString:location relativeToURL:target] absoluteURL];
        target = TLRepairRedirect(target, next) ? next : nil;
        if (!target) TLImportantLog(@"HTTP redirect rejected");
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
    return keepAlive && !remaining && cursor == available && !mbedtls_ssl_get_bytes_avail(&ssl) &&
           verifyTLS == [TLHTTP verifyCertificates];
}

- (BOOL)stillOpen {
    // Media and audio pools can outlive a change in Advanced.
    if (verifyTLS != [TLHTTP verifyCertificates]) return NO;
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
        return TLRepairRedirect(target, next) ? [self open:next method:@"GET" headers:fields body:nil] : nil;
    }
    return http;
}

+ (NSData *)fetch:(NSURL *)target headers:(NSDictionary *)fields body:(NSData *)body limit:(NSUInteger)limit {
    return [self fetch:target headers:fields body:body limit:limit status:NULL];
}

+ (NSData *)fetch:(NSURL *)target headers:(NSDictionary *)fields body:(NSData *)body limit:(NSUInteger)limit status:(int *)code {
    // API and thumbnail requests share a pool separate from media sessions.
    NSString *host = [target host];
    if (![[target scheme] isEqualToString:@"https"] || [target user] || [target port] ||
        (![host isEqualToString:@"www.youtube.com"] && ![host isEqualToString:@"i.ytimg.com"]))
        return [[self open:target method:body ? @"POST" : @"GET" headers:fields body:body] dataWithLimit:limit];
    TLConnectionPool *pool = [self sharedPool];
    TLHTTP *http = [self pooledRequest:target fields:fields body:body pool:pool segment:NO];
    if (code) *code = http.status;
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
