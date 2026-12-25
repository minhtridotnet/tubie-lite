#import "HTTP.h"
#include <pthread.h>
#include <psa/crypto.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <stdlib.h>
#include <string.h>

static mbedtls_x509_crt roots;
static pthread_once_t initializeTLS = PTHREAD_ONCE_INIT;
static BOOL ready;

static void loadRoots(void) {
    mbedtls_x509_crt_init(&roots);
    if (psa_crypto_init() != 0) return;
    NSString *path = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
    NSMutableData *pem = [NSMutableData dataWithContentsOfFile:path];
    [pem appendBytes:"" length:1];
    ready = mbedtls_x509_crt_parse(&roots, [pem bytes], [pem length]) >= 0 && roots.raw.len != 0;
}

@implementation TLHTTP
@synthesize status, headers, url;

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
    if (mbedtls_ssl_setup(&ssl, &config) || mbedtls_ssl_set_hostname(&ssl, host) ||
        mbedtls_net_connect(&socket, host, "443", MBEDTLS_NET_PROTO_TCP)) return NO;
    int enabled = 1;
    struct timeval timeout = { 15, 0 };
    setsockopt(socket.fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    setsockopt(socket.fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    mbedtls_ssl_set_bio(&ssl, &socket, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);
    return mbedtls_ssl_handshake(&ssl) == 0;
}

- (BOOL)write:(NSData *)data {
    NSUInteger offset = 0;
    while (offset < [data length]) {
        int n = mbedtls_ssl_write(&ssl, (const unsigned char *)[data bytes] + offset, [data length] - offset);
        if (n <= 0) return NO;
        offset += n;
    }
    return YES;
}

- (int)fill {
    if (cursor < available) return available - cursor;
    cursor = 0;
    available = mbedtls_ssl_read(&ssl, buffer, sizeof(buffer));
    if (available == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) available = 0;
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
    NSMutableString *head = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nConnection: close\r\nAccept-Encoding: identity\r\n", method, path, [url host]];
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
    status = [[line substringFromIndex:9] intValue];
    NSMutableDictionary *response = [NSMutableDictionary dictionary];
    for (int i = 0; i < 100; i++) {
        line = [self line];
        if (!line) return NO;
        if (![line length]) {
            headers = [response retain];
            chunked = [[[headers objectForKey:@"transfer-encoding"] lowercaseString] isEqualToString:@"chunked"];
            NSString *size = [headers objectForKey:@"content-length"];
            remaining = size && !chunked ? [size longLongValue] : -1;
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
        if (![http connect] || ![http request:method fields:fields body:body]) {
            [http release];
            return nil;
        }
        NSString *location = [http->headers objectForKey:@"location"];
        if (http->status < 300 || http->status >= 400 || !location || body) return [http autorelease];
        target = [[NSURL URLWithString:location relativeToURL:target] absoluteURL];
        [http release];
    }
    return nil;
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
            remaining = 0;
            return 0;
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
    if (status != 200 || remaining > (long long)limit) return nil;
    NSMutableData *body = [NSMutableData data];
    unsigned char bytes[4096];
    int n;
    while ((n = [self read:bytes length:sizeof(bytes)]) > 0) {
        if ([body length] + n > limit) return nil;
        [body appendBytes:bytes length:n];
    }
    return n < 0 ? nil : body;
}
@end
