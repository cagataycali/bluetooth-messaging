LOCAL_PATH := $(call my-dir)
CORE := $(LOCAL_PATH)/../../../../core

include $(CLEAR_VARS)
LOCAL_MODULE := btm_jni
LOCAL_SRC_FILES := btm_jni.c $(patsubst $(LOCAL_PATH)/%,%,$(wildcard $(CORE)/src/btm*.c) $(wildcard $(CORE)/src/monocypher/*.c))
LOCAL_C_INCLUDES := $(CORE)/include
LOCAL_CFLAGS := -std=c99 -O2 -Wall -Wextra -fvisibility=hidden -ffunction-sections
LOCAL_LDFLAGS := -Wl,--gc-sections -Wl,-z,max-page-size=16384
LOCAL_LDLIBS := -lm
include $(BUILD_SHARED_LIBRARY)
