# Tubie Lite third-party notices

Tubie Lite adapts the networking, proxy and InnerTube logic from [tubie-ios](https://github.com/minhtridotnet/tubie-ios), copyright 2026 Samcejko (original Tubie) and minhtridotnet (modifications). The MIT license and both copyright notices are in LICENSE. The bundled JSON tokenizer is part of Tubie Lite and uses the same MIT license.

[Mbed TLS 3.6.7](https://github.com/Mbed-TLS/mbedtls/releases/tag/mbedtls-3.6.7) provides TLS 1.2 and certificate validation. Tubie Lite uses the Apache License 2.0 option. The build includes the upstream license and retains the original source notices. Tubie Lite changes the build configuration and supplies its own clock and entropy functions.

The [Mozilla CA bundle](https://curl.se/ca/) is distributed under the Mozilla Public License 2.0. The build downloads the PEM file from curl, retaining its notices, and includes the MPL 2.0 text. The original certificate data is available from the linked source.
