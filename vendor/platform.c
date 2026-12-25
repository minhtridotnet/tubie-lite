#include "mbedtls/build_info.h"
#include "mbedtls/platform_time.h"
#include "mbedtls/entropy.h"
#include <sys/time.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>

mbedtls_ms_time_t mbedtls_ms_time(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (mbedtls_ms_time_t)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

int mbedtls_hardware_poll(void *context, unsigned char *output, size_t length, size_t *written) {
    (void)context;
    *written = 0;
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd < 0) return MBEDTLS_ERR_ENTROPY_SOURCE_FAILED;
    while (*written < length) {
        ssize_t n = read(fd, output + *written, length - *written);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            close(fd);
            return MBEDTLS_ERR_ENTROPY_SOURCE_FAILED;
        }
        *written += (size_t)n;
    }
    close(fd);
    return 0;
}
