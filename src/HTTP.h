#import <Foundation/Foundation.h>
#import <mbedtls/ssl.h>
#import <mbedtls/net_sockets.h>
#import <mbedtls/ctr_drbg.h>
#import <mbedtls/entropy.h>

#import "ConnectionPool.h"

@class TLJob;

@interface TLHTTP : NSObject <TLConnection> {
    mbedtls_net_context socket;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config config;
    mbedtls_ctr_drbg_context random;
    mbedtls_entropy_context entropy;
    unsigned char buffer[4096];
    int cursor, available, status;
    long long remaining, chunk;
    BOOL chunked, keepAlive, timedOut, verifyTLS;
    NSDictionary *headers;
    NSURL *url;
}
@property(nonatomic,readonly) int status;
@property(nonatomic,readonly) NSURL *url;
@property(nonatomic,readonly) NSDictionary *headers;
+ (TLHTTP *)open:(NSURL *)url method:(NSString *)method headers:(NSDictionary *)headers body:(NSData *)body;
+ (NSData *)fetch:(NSURL *)url headers:(NSDictionary *)headers body:(NSData *)body limit:(NSUInteger)limit;
+ (TLHTTP *)segment:(NSURL *)url headers:(NSDictionary *)headers pool:(TLConnectionPool *)pool;
- (void)recycle:(TLConnectionPool *)pool;
+ (void)setCurrentJob:(TLJob *)job;
+ (TLHTTP *)playlist:(NSURL *)url headers:(NSDictionary *)headers;
+ (NSData *)fetch:(NSURL *)url headers:(NSDictionary *)headers body:(NSData *)body limit:(NSUInteger)limit status:(int *)status;
+ (void)clearIdleConnections;
+ (BOOL)verifyCertificates;
+ (void)setVerifyCertificates:(BOOL)enabled;
+ (NSUInteger)rootCertificateCount;
- (int)read:(void *)bytes length:(int)length;
- (NSData *)dataWithLimit:(NSUInteger)limit;
@end
