# Overpulse OS ARM64 AOSP product (GSI-style system image).
# tools/build-aosp.sh stages the files under prebuilt/ before the build.

$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_system.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/handheld_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/telephony_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/aosp_product.mk)

# GSI release settings: product and system_ext live inside system.img.
$(call inherit-product, $(SRC_TARGET_DIR)/product/gsi_release.mk)

# 4D Holographic UI, Diamond App Drawer and AI Companion Suite.
# tools/build-aosp.sh generates this file before the build.
$(call inherit-product, device/overpulse/common/overpulse_holo.mk)

# Unified master upgrade: universal hardware auto-probe, Ultron orb bridge,
# PC compatibility bridge, and Google Play certification/keys isolation.
# tools/build-aosp.sh generates this file before the build.
$(call inherit-product, device/overpulse/common/overpulse_unified.mk)

# OverPulse Desktop Gaming Edition (com.overpulse.desktop) desktop shell.
# tools/build-aosp.sh generates this file before the build.
$(call inherit-product, device/overpulse/common/overpulse_desktop.mk)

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
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-dev-doctor:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-dev-doctor \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-dev-profile:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-dev-profile \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-os-package:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-os-package \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-os-patch:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-os-patch \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-pc-launch:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-pc-launch \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-supervisor:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-supervisor \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-super-optimize:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-super-optimize \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-layout-patch:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-layout-patch \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-hub-tune:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-hub-tune \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-su-gate:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-su-gate \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-map-helper:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-map-helper \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-camera-helper:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-camera-helper \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-device-care:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-device-care \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-upgrade-manager:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-upgrade-manager \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-startup.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-startup.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-tier-early.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-tier-early.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/PROBLEMS-AND-FIXES.md:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/PROBLEMS-AND-FIXES.md \
    $(LOCAL_PATH)/prebuilt/overpulse-os/README.md:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/README.md \
    $(LOCAL_PATH)/prebuilt/overpulse-os/SHA256SUMS:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/SHA256SUMS \
    $(LOCAL_PATH)/prebuilt/overpulse-os/setup.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/setup.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/start.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/start.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/uninstall.sh:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/uninstall.sh \
    $(LOCAL_PATH)/prebuilt/overpulse-os/hub-ui/index.html:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/hub-ui/index.html \
    $(LOCAL_PATH)/prebuilt/overpulse-os/hub-ui/server.py:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/hub-ui/server.py \
    $(LOCAL_PATH)/prebuilt/overpulse-os/hub-ui/mood_state.py:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/hub-ui/mood_state.py \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/stack-versions.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/stack-versions.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/obtainium-apps.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/obtainium-apps.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/privacy-net.conf:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/privacy-net.conf \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/gaming-profiles.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/gaming-profiles.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/layout-modes.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/layout-modes.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/keymap-cpugpu-hub.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/keymap-cpugpu-hub.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/device-care.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/device-care.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/maps-sources.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/maps-sources.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/camera-ai.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/camera-ai.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/os_modes.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/os_modes.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/modes.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/modes.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/opencode/opencode.json:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/opencode/opencode.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-opencode:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-opencode \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-agent-save-key:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-agent-save-key \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/agent-settings.env:$(TARGET_COPY_OUT_SYSTEM)/etc/overpulse/agent-settings.env \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-ultron-server:$(TARGET_COPY_OUT_SYSTEM)/bin/overpulse-ultron-server \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-bg-ai:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-bg-ai \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/background-ai-roles.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/background-ai-roles.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-profile-pack:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-profile-pack \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-game-handoff:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-game-handoff \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/first-boot.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/first-boot.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/ai-slots.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/ai-slots.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/lockscreen-assistant.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/lockscreen-assistant.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/mood-lockscreen.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/mood-lockscreen.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/nav-circle.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/nav-circle.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/command-center.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/command-center.json \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-snapshot:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-snapshot \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-self-heal:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-self-heal \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-bench-loop:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-bench-loop \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-recipe:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-recipe \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-plugin:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-plugin \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-sandbox:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-sandbox \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-ai-fast:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-ai-fast \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-ai-slot:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-ai-slot \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-mood-drawer:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-mood-drawer \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-nav-circle:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-nav-circle \
    $(LOCAL_PATH)/prebuilt/overpulse-os/overpulse-ultron:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/overpulse-ultron \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/llama-fast-flags.env:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/llama-fast-flags.env \
    $(LOCAL_PATH)/prebuilt/overpulse-os/config/overpulse/stack-versions-2026.json:$(TARGET_COPY_OUT_SYSTEM)/opt/overpulse-os/config/overpulse/stack-versions-2026.json
