#!/usr/bin/env python3
"""OverPulse OS main settings window (PyQt6).

Implements the OverPulse OS Main Settings & AI Omni-Nexus blueprint:
touch and palm/parchment rejection, RGB hinge lighting, AI model toggles,
complete Android system settings sections with ADB bridge/intents, and a
non-destructive hook to attach the window to an existing OverPulse OS shell.
"""
import copy
import json
import os
import subprocess
import sys
import tempfile

from PyQt6.QtCore import Qt, pyqtSignal
from PyQt6.QtGui import QBrush, QColor, QLinearGradient, QPainter
from PyQt6.QtWidgets import (
    QApplication,
    QCheckBox,
    QDial,
    QFrame,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMainWindow,
    QPushButton,
    QScrollArea,
    QSlider,
    QStatusBar,
    QVBoxLayout,
    QWidget,
)

CONFIG_PATH = os.path.expanduser("~/.overpulse_settings.json")

DEFAULT_CONFIG = {
    "touch_enabled": True,
    "palm_parchment_rejection": True,
    "rgb_glow_enabled": True,
    "rgb_intensity": 80,
    "hinge_depth": 65,
    "ai_models": {
        "ChatGPT": True,
        "Claude": True,
        "Gemini": True,
        "Grok": True,
        "Local Ollama": True,
    },
    "android_toggles": {
        "wifi": True,
        "bluetooth": True,
        "nfc": True,
        "adaptive_brightness": True,
        "high_refresh_120hz": True,
        "power_saver": False,
        "biometric_lock": True,
    },
}

ANDROID_SECTIONS = [
    (
        "Connections & Network",
        "Wi-Fi, Bluetooth, 5G Mobile Data, NFC, Hotspot, VPN",
        [
            ("wifi", "Wi-Fi & OverPulse Link"),
            ("bluetooth", "Bluetooth Peripherals"),
            ("nfc", "NFC & Contactless"),
        ],
    ),
    (
        "Display, Sound & Notifications",
        "120Hz Refresh Rate, Adaptive Brightness, Do Not Disturb, Edge Lighting",
        [
            ("adaptive_brightness", "Adaptive Brightness"),
            ("high_refresh_120hz", "120Hz Smooth Motion Display"),
        ],
    ),
    (
        "Apps, Battery & Storage",
        "Permissions, Power Saver, RAM Plus, App Drawer & Defaults",
        [
            ("power_saver", "Adaptive Battery & Power Saver"),
        ],
    ),
    (
        "Security, Privacy & System",
        "Biometrics, Location, Developer Options, Android & OverPulse Updates",
        [
            ("biometric_lock", "Fingerprint & Face Biometric Lock"),
        ],
    ),
]

ANDROID_INTENT_MAP = {
    "Connections & Network": "android.settings.WIRELESS_SETTINGS",
    "Display, Sound & Notifications": "android.settings.DISPLAY_SETTINGS",
    "Apps, Battery & Storage": "android.settings.APPLICATION_SETTINGS",
    "Security, Privacy & System": "android.settings.SECURITY_SETTINGS",
}


def deep_merge(base, override):
    """Merge nested dictionaries without dropping default entries."""
    result = copy.deepcopy(base)
    if isinstance(override, dict):
        for key, value in override.items():
            if isinstance(value, dict) and isinstance(result.get(key), dict):
                result[key] = deep_merge(result[key], value)
            else:
                result[key] = copy.deepcopy(value)
    return result


class PrismHingeBar(QFrame):
    """Vertical rainbow prism hinge bar with adjustable RGB glow intensity."""

    def __init__(self, intensity=80):
        super().__init__()
        self.intensity = max(0, min(100, int(intensity)))
        self.setFixedWidth(16)

    def set_intensity(self, value: int):
        self.intensity = max(0, min(100, int(value)))
        self.update()

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing)
        alpha = int(40 + (self.intensity / 100.0) * 215)
        grad = QLinearGradient(0, 0, 0, self.height())
        grad.setColorAt(0.0, QColor(0, 240, 255, alpha))
        grad.setColorAt(0.25, QColor(255, 190, 0, alpha))
        grad.setColorAt(0.5, QColor(255, 0, 170, alpha))
        grad.setColorAt(0.75, QColor(140, 82, 255, alpha))
        grad.setColorAt(1.0, QColor(0, 255, 136, alpha))
        painter.setBrush(QBrush(grad))
        painter.setPen(Qt.PenStyle.NoPen)
        painter.drawRoundedRect(2, 6, 12, self.height() - 12, 6, 6)
        painter.end()


class OverPulseMainSettingsWindow(QMainWindow):
    """Primary Main Window for OverPulse OS & Android Settings."""

    settings_changed = pyqtSignal(dict)

    def __init__(self, parent=None, fullscreen=False):
        super().__init__(parent)
        self.config_path = CONFIG_PATH
        self.config = self._load_config()
        self._dirty = False
        self.setWindowTitle("OverPulse OS — Main Settings")
        self.setWindowFlags(Qt.WindowType.Window)
        self.resize(480, 860)

        self.setStyleSheet(
            """
            QMainWindow, QWidget#CentralRoot {
                background-color: #090C18;
                color: #EAF6FF;
                font-family: 'Segoe UI', sans-serif;
            }
            QFrame#Card {
                background-color: rgba(20, 26, 48, 225);
                border: 1px solid rgba(0, 240, 255, 110);
                border-radius: 16px;
            }
            QFrame#ActiveCard {
                background-color: rgba(26, 32, 62, 245);
                border: 2px solid #00F0FF;
                border-radius: 16px;
            }
            QLineEdit {
                background-color: rgba(18, 24, 44, 225);
                border: 1px solid rgba(168, 85, 247, 150);
                border-radius: 12px;
                padding: 8px 12px;
                color: #FFFFFF;
            }
            QPushButton {
                background-color: rgba(30, 40, 72, 225);
                border: 1px solid rgba(0, 240, 255, 130);
                border-radius: 10px;
                padding: 7px 14px;
                font-weight: bold;
                color: #EAF6FF;
            }
            QPushButton:hover {
                border: 1px solid #FF00AA;
            }
            QStatusBar {
                background-color: #060812;
                color: #00F0FF;
                font-size: 11px;
            }
            """
        )

        central = QWidget()
        central.setObjectName("CentralRoot")
        self.setCentralWidget(central)

        root = QHBoxLayout(central)
        root.setContentsMargins(10, 10, 14, 10)
        root.setSpacing(12)

        # Left Rainbow Prism Hinge Bar
        rgb_on = bool(self.config.get("rgb_glow_enabled", True))
        self.hinge_bar = PrismHingeBar(
            self.config.get("rgb_intensity", 80) if rgb_on else 0
        )
        root.addWidget(self.hinge_bar)

        # Main Settings Column
        main_col = QVBoxLayout()
        root.addLayout(main_col)

        # Top Header Bar
        header = QHBoxLayout()
        title_lbl = QLabel("✦ OVERPULSE SETTINGS")
        title_lbl.setStyleSheet(
            "font-size: 16px; font-weight: bold; color: #00F0FF;"
        )
        header.addWidget(title_lbl)
        header.addStretch()

        self.fs_btn = QPushButton(
            "🗗 Windowed" if fullscreen else "⛶ Fullscreen"
        )
        self.fs_btn.clicked.connect(self._toggle_fullscreen)
        header.addWidget(self.fs_btn)
        main_col.addLayout(header)

        # Live Search Bar
        self.search_input = QLineEdit()
        self.search_input.setPlaceholderText(
            "Search OverPulse OS, Touch, RGB & Android settings..."
        )
        self.search_input.textChanged.connect(self._filter_cards)
        main_col.addWidget(self.search_input)

        # Scrollable Settings Cards
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        container = QWidget()
        self.cards_layout = QVBoxLayout(container)
        self.cards_layout.setSpacing(12)
        scroll.setWidget(container)
        main_col.addWidget(scroll)

        self.cards = []
        self.android_checkboxes = {}
        self.android_buttons = {}
        self.ai_checkboxes = {}
        self._build_all_sections()

        # Bottom Action Row
        bottom = QHBoxLayout()
        save_btn = QPushButton("Apply & Sync OS")
        save_btn.setStyleSheet(
            "background-color: #00A8B5; color: #050811; border: none;"
        )
        save_btn.clicked.connect(self._save_and_sync)

        close_btn = QPushButton("Exit Settings")
        close_btn.setStyleSheet(
            "background-color: #D94826; border: none; color: white;"
        )
        close_btn.clicked.connect(self.close)

        bottom.addWidget(save_btn)
        bottom.addStretch()
        bottom.addWidget(close_btn)
        main_col.addLayout(bottom)

        # Status Bar
        self.status_bar = QStatusBar()
        self.setStatusBar(self.status_bar)
        self.status_bar.showMessage(
            "OverPulse Main Settings Ready • Touch & RGB Active"
        )

        if fullscreen:
            self.showFullScreen()

    def _toggle_fullscreen(self):
        if self.isFullScreen():
            self.showNormal()
            self.fs_btn.setText("⛶ Fullscreen")
        else:
            self.showFullScreen()
            self.fs_btn.setText("🗗 Windowed")

    def _load_config(self):
        if os.path.exists(self.config_path):
            try:
                with open(self.config_path, "r", encoding="utf-8") as fh:
                    data = json.load(fh)
                if isinstance(data, dict):
                    return deep_merge(DEFAULT_CONFIG, data)
            except Exception:
                pass
        return copy.deepcopy(DEFAULT_CONFIG)

    def _make_card(self, title: str, subtitle: str, active: bool = False):
        card = QFrame()
        card.setObjectName("ActiveCard" if active else "Card")
        card.setProperty("search_text", f"{title} {subtitle}".lower())
        layout = QVBoxLayout(card)
        t = QLabel(f"<b>{title}</b>")
        t.setStyleSheet("font-size: 14px; color: #00F0FF; border: none;")
        s = QLabel(subtitle)
        s.setStyleSheet("font-size: 11px; color: #A6B8D4; border: none;")
        s.setWordWrap(True)
        layout.addWidget(t)
        layout.addWidget(s)
        self.cards_layout.addWidget(card)
        self.cards.append(card)
        return layout

    def _build_all_sections(self):
        # 1. Touch, Palm/Parchment Rejection & Built-In RGB Lights
        touch_box = self._make_card(
            "Touch, Parchment Lock & RGB Glow",
            "Enable/disable touchscreen input, block palm/parchment touches, and control built-in RGB lights",
            active=True,
        )

        self.cb_touch = QCheckBox("Master Touchscreen Input Enabled")
        self.cb_touch.setChecked(bool(self.config.get("touch_enabled", True)))
        self.cb_touch.toggled.connect(self._toggle_touch_screen)
        touch_box.addWidget(self.cb_touch)

        self.cb_palm = QCheckBox(
            "Accidental Palm & Parchment Touch Rejection"
        )
        self.cb_palm.setChecked(
            bool(self.config.get("palm_parchment_rejection", True))
        )
        self.cb_palm.toggled.connect(
            lambda v: self._update_key("palm_parchment_rejection", v)
        )
        touch_box.addWidget(self.cb_palm)

        self.cb_rgb = QCheckBox("Built-In RGB Touch & Hinge Lighting")
        self.cb_rgb.setChecked(bool(self.config.get("rgb_glow_enabled", True)))
        self.cb_rgb.toggled.connect(self._toggle_rgb)
        touch_box.addWidget(self.cb_rgb)

        rgb_row = QHBoxLayout()
        rgb_row.addWidget(QLabel("RGB Glow Intensity:"))
        self.rgb_slider = QSlider(Qt.Orientation.Horizontal)
        self.rgb_slider.setRange(0, 100)
        self.rgb_slider.setValue(int(self.config.get("rgb_intensity", 80)))
        self.rgb_slider.valueChanged.connect(self._on_rgb_slider)
        self.rgb_slider.setEnabled(self.cb_rgb.isChecked())
        rgb_row.addWidget(self.rgb_slider)

        self.rgb_value_lbl = QLabel(f"{self.rgb_slider.value()}%")
        self.rgb_value_lbl.setMinimumWidth(38)
        rgb_row.addWidget(self.rgb_value_lbl)

        self.dial = QDial()
        self.dial.setRange(0, 100)
        self.dial.setValue(int(self.config.get("hinge_depth", 65)))
        self.dial.setFixedSize(46, 46)
        self.dial.setToolTip(f"Hinge depth: {self.dial.value()}")
        self.dial.valueChanged.connect(self._on_hinge_depth)
        rgb_row.addWidget(self.dial)
        touch_box.addLayout(rgb_row)

        # 2. AI Omni-Nexus & Models
        ai_box = self._make_card(
            "AI Omni-Nexus & Models",
            "ChatGPT, Claude, Gemini, Grok & Local Ollama unified gateway",
        )
        for model_name, enabled in self.config.get(
            "ai_models", DEFAULT_CONFIG["ai_models"]
        ).items():
            cb = QCheckBox(f"Enable {model_name}")
            cb.setChecked(bool(enabled))
            cb.toggled.connect(
                lambda v, m=model_name: self._update_nested("ai_models", m, v)
            )
            ai_box.addWidget(cb)
            self.ai_checkboxes[model_name] = cb

        # 3. Complete Android System Settings
        for title, subtitle, toggles in ANDROID_SECTIONS:
            sec_box = self._make_card(title, subtitle)
            card = self.cards[-1]
            labels = [label for _, label in toggles]
            open_label = (
                f"Open Native Android {title.split('&')[0].strip()} Intent"
            )
            card.setProperty(
                "search_text",
                (
                    f"{title} {subtitle} {' '.join(labels)} {open_label}"
                ).lower(),
            )
            for key, label in toggles:
                cb = QCheckBox(label)
                cb.setChecked(
                    bool(
                        self.config.get("android_toggles", {}).get(
                            key, DEFAULT_CONFIG["android_toggles"].get(key, True)
                        )
                    )
                )
                cb.toggled.connect(
                    lambda v, k=key: self._update_nested(
                        "android_toggles", k, v
                    )
                )
                sec_box.addWidget(cb)
                self.android_checkboxes[key] = cb
            open_android_btn = QPushButton(open_label)
            open_android_btn.clicked.connect(
                lambda _, t=title: self._launch_android_intent(t)
            )
            sec_box.addWidget(open_android_btn)
            self.android_buttons[title] = open_android_btn

        self.cards_layout.addStretch()

    def _mark_dirty(self, message=None):
        self._dirty = True
        if message:
            self.status_bar.showMessage(message)

    def _toggle_touch_screen(self, enabled: bool):
        self.config["touch_enabled"] = bool(enabled)
        state = "1" if enabled else "0"
        self._run_adb(
            ["shell", "settings", "put", "system", "touch_exploration_enabled", state]
        )
        self._dirty = True
        self.status_bar.showMessage(
            f"Touchscreen Input: {'ENABLED' if enabled else 'DISABLED'}"
        )

    def _toggle_rgb(self, enabled: bool):
        self.config["rgb_glow_enabled"] = bool(enabled)
        self.rgb_slider.setEnabled(bool(enabled))
        self.hinge_bar.set_intensity(
            int(self.config.get("rgb_intensity", 80)) if enabled else 0
        )
        self._dirty = True
        self.status_bar.showMessage(
            f"Built-In RGB Lights: {'ON' if enabled else 'OFF'}"
        )

    def _on_rgb_slider(self, value: int):
        self.config["rgb_intensity"] = int(value)
        self.rgb_value_lbl.setText(f"{int(value)}%")
        if self.config.get("rgb_glow_enabled", True):
            self.hinge_bar.set_intensity(int(value))
        self._mark_dirty(f"RGB glow intensity: {int(value)}%")

    def _on_hinge_depth(self, value: int):
        self.config["hinge_depth"] = int(value)
        self.dial.setToolTip(f"Hinge depth: {int(value)}")
        self._mark_dirty(f"Hinge depth: {int(value)}")

    def _update_key(self, key: str, value):
        self.config[key] = value
        self._mark_dirty(f"Updated {key}")

    def _update_nested(self, group: str, key: str, value):
        if not isinstance(self.config.get(group), dict):
            self.config[group] = {}
        self.config[group][key] = value
        self._mark_dirty(f"Updated {group}.{key}")

    def _filter_cards(self, text: str):
        q = text.strip().lower()
        visible_count = 0
        for card in self.cards:
            haystack = str(card.property("search_text") or "").lower()
            visible = (not q) or (q in haystack)
            card.setVisible(visible)
            if visible:
                visible_count += 1
        if q:
            self.status_bar.showMessage(
                f"{visible_count} section(s) match '{text.strip()}'"
            )
        else:
            self.status_bar.showMessage(
                "OverPulse Main Settings Ready • Touch & RGB Active"
            )

    def _run_adb(self, args):
        try:
            subprocess.Popen(
                ["adb"] + list(args),
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except Exception:
            pass

    def _launch_android_intent(self, section: str):
        action = ANDROID_INTENT_MAP.get(
            section, "android.settings.SETTINGS"
        )
        self._run_adb(["shell", "am", "start", "-a", action])
        self.status_bar.showMessage(f"Launched Android Intent: {action}")

    def _save_config(self):
        path = self.config_path
        directory = os.path.dirname(os.path.abspath(path))
        os.makedirs(directory, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(
            prefix=".overpulse_settings.", suffix=".tmp", dir=directory
        )
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(self.config, fh, indent=2)
                fh.write("\n")
            os.chmod(tmp_path, 0o644)
            os.replace(tmp_path, path)
        except Exception:
            if os.path.exists(tmp_path):
                os.unlink(tmp_path)
            raise

    def _save_and_sync(self):
        try:
            self._save_config()
        except OSError as exc:
            self.status_bar.showMessage(f"Could not save settings: {exc}")
            return
        self._dirty = False
        self.settings_changed.emit(self.config)
        self.status_bar.showMessage("Settings Saved & Synced to OverPulse OS")

    def closeEvent(self, event):
        if self._dirty:
            self.status_bar.showMessage(
                "Closing with unsaved changes • use Apply & Sync OS to save"
            )
        super().closeEvent(event)


def set_as_main_settings(os_shell_instance, fullscreen=False):
    """Attach this window as the primary settings window on an OS shell.

    Does not modify the core OS script. The shell gets `settings_window`,
    and its `open_settings` callable shows and focuses the window.
    """
    main_settings = OverPulseMainSettingsWindow(fullscreen=fullscreen)
    os_shell_instance.settings_window = main_settings
    os_shell_instance.open_settings = lambda: (
        main_settings.show(),
        main_settings.raise_(),
        main_settings.activateWindow(),
    )
    return main_settings


def main(argv=None):
    argv = list(sys.argv if argv is None else argv)
    app = QApplication(argv)
    main_win = OverPulseMainSettingsWindow(fullscreen="--fullscreen" in argv)
    if not main_win.isVisible():
        main_win.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
