TARGET = iphone:clang:16.5:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = TrueFearBypass
TrueFearBypass_FILES = bypass.m
TrueFearBypass_FRAMEWORKS = Foundation UIKit StoreKit
TrueFearBypass_CFLAGS = -fobjc-arc -O2

include $(THEOS_MAKE_PATH)/library.mk
