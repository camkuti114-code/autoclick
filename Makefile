TARGET := iphone:clang:latest:14.0
ARCHS  := arm64 arm64e
INSTALL_TARGET_PROCESSES := SpringBoard YourApp

include $(THEOS)/makefiles/common.mk
TWEAK_NAME = FBHook
FBHook_FILES = Tweak.xm
FBHook_FRAMEWORKS = UIKit Foundation WebKit
FBHook_CFLAGS = -fobjc-arc
include $(THEOS_MAKE_PATH)/tweak.mk
