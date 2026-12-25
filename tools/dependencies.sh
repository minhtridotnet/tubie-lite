#!/bin/bash
set -euo pipefail
version=3.6.7
mkdir -p vendor/mbedtls Resources/licenses
curl -fsSL --retry 3 "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$version/mbedtls-$version.tar.bz2" |
    tar -xj -C vendor/mbedtls --strip-components=1
config=vendor/mbedtls/include/mbedtls
mv "$config/mbedtls_config.h" "$config/mbedtls_config_default.h"
cp vendor/config.h "$config/mbedtls_config.h"
curl -fsSL --retry 3 https://curl.se/ca/cacert.pem -o Resources/cacert.pem
grep -q 'BEGIN CERTIFICATE' Resources/cacert.pem
cp LICENSE THIRD-PARTY-NOTICES.md Resources/licenses/
cp vendor/mbedtls/LICENSE Resources/licenses/MbedTLS.txt
curl -fsSL --retry 3 https://raw.githubusercontent.com/spdx/license-list-data/v3.26.0/text/MPL-2.0.txt -o Resources/licenses/MPL-2.0.txt
