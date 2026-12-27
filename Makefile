ARCHS = armv6 armv7
TARGET = iphone:clang:5.1:3.1.3
TARGET_OS_DEPLOYMENT_VERSION = 3.1.3
DEBUG = 0
include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = TubieLite
TubieLite_FILES = $(wildcard src/*.m) src/Transport.c src/Codec.c vendor/platform.c $(wildcard vendor/mbedtls/library/*.c)
TubieLite_FRAMEWORKS = UIKit Foundation MediaPlayer CoreGraphics AudioToolbox QuartzCore
TubieLite_CFLAGS = -Os -miphoneos-version-min=3.1.3 -Ivendor/mbedtls/include -Ivendor/mbedtls/library
TubieLite_CFLAGS += -fvisibility=hidden -Wno-error -Wno-deprecated-declarations
# UIKit 5.1 declares block types unconditionally. CI checks the app for block usage.
TubieLite_OBJCFLAGS = -fno-objc-arc -fblocks
TubieLite_OBJCFLAGS += -DTL_BUILD_ID=\"$(or $(GITHUB_SHA),local)\"
armv6_CFLAGS += -mno-thumb -DMBEDTLS_NO_UDBL_DIVISION
TubieLite_LDFLAGS = -Wl,-no_pie
TubieLite_CODESIGN_FLAGS = -Hsha1 -S

include $(THEOS)/makefiles/application.mk

before-all::
	test -f vendor/mbedtls/include/mbedtls/ssl.h
	test -s Resources/cacert.pem

after-stage::
	ldid -Hsha1 -S "$(THEOS_STAGING_DIR)/Applications/TubieLite.app/TubieLite"

.PHONY: artifacts
artifacts: stage
	python3 tools/package.py "$(THEOS_STAGING_DIR)"
