# Overpulse OS ARM64 AOSP product (GSI-style system image).
# tools/build-aosp.sh stages the files under prebuilt/ before the build.

$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_system.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/handheld_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/telephony_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/aosp_product.mk)

# GSI release settings: product and system_ext live inside system.img.
$(call inherit-product, $(SRC_TARGET_DIR)/product/gsi_release.mk)

PRODUCT_NAME := overpulse_arm64
PRODUCT_DEVICE := overpulse_arm64
PRODUCT_BRAND := Overpulse
PRODUCT_MODEL := Overpulse OS on ARM64
PRODUCT_MANUFACTURER := Overpulse
PRODUCT_ENFORCE_ARTIFACT_PATH_REQUIREMENTS := relaxed

# Overpulse OS payload: scripts in /system/opt/overpulse-os, init rc in
# /system/etc/init. The scripts are started with /system/bin/sh, so they do
# not need an execute bit on the system image.
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/prebuilt/overpulse.rc:$(TARGET_COPY_OUT_SYSTEM)/etc/init/overpulse.rc \
    $(LOCAL_PATH)/prebuilt/overpulse-os/aicore-android.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/aicore-android.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/aicore-pc.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/aicore-pc.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/android-worker.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/android-worker.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/apply-overpulse-tier.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/apply-overpulse-tier.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/bgworker.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/bgworker.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/boot-hook.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/boot-hook.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/install.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/install.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-all-in.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-all-in.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-auto-repair.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-auto-repair.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-autocheck.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-autocheck.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-hub-ui:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-hub-ui \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-hub-scan:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-hub-scan \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-supervisor:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-supervisor \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-startup.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-startup.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-tier-early.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-tier-early.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/PROBLEMS-AND-FIXES.md:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/PROBLEMS-AND-FIXES.md \
    $(LOCAL_PATH)/prebuilt/overpulse-os/README.md:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/README.md \
    $(LOCAL_PATH)/prebuilt/overpulse-os/SHA256SUMS:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/SHA256SUMS \
    $(LOCAL_PATH)/prebuilt/overpulse-os/setup.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/setup.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/start.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/start.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/uninstall.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/uninstall.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/hub-ui/index.html:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/hub-ui/index.html \
    $(LOCAL_PATH)/prebuilt/overpulse-os/hub-ui/server.py:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/hub-ui/server.py
