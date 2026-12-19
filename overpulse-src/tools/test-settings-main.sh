#!/usr/bin/env bash
# Headless smoke test for overpulse_settings_main.py.
# Verifies the PyQt6 app imports, builds its window, and saves settings.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
SETTINGS="$REPO/overpulse_settings_main.py"
PYTHON_BIN="${1:-${PYTHON:-python3}}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export XDG_RUNTIME_DIR="$TMP/runtime"
export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-offscreen}"
export QT_OPENGL="${QT_OPENGL:-software}"
export LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-1}"
export PYTHONDONTWRITEBYTECODE=1
mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

"$PYTHON_BIN" - "$SETTINGS" "$TMP" <<'PY'
import importlib.util
import json
import os
import sys
from pathlib import Path


settings_path = Path(sys.argv[1])
tmp_dir = Path(sys.argv[2])

try:
    import PyQt6  # noqa: F401
except ModuleNotFoundError:
    print(
        "FAIL: PyQt6 is not installed for this Python interpreter. "
        "Install PyQt6 or pass a Python interpreter that has it.",
        file=sys.stderr,
    )
    raise SystemExit(2)

spec = importlib.util.spec_from_file_location("overpulse_settings_main", settings_path)
if spec is None or spec.loader is None:
    raise SystemExit(f"FAIL: cannot load module spec from {settings_path}")
settings = importlib.util.module_from_spec(spec)
spec.loader.exec_module(settings)

for name in (
    "DEFAULT_CONFIG",
    "OverPulseMainSettingsWindow",
    "PrismHingeBar",
    "set_as_main_settings",
):
    if not hasattr(settings, name):
        raise SystemExit(f"FAIL: imported settings module is missing {name}")
print("ok    overpulse_settings_main.py imports")

from PyQt6.QtWidgets import QApplication

app = QApplication.instance() or QApplication(["overpulse-settings-smoke"])
window = settings.OverPulseMainSettingsWindow()
emitted = []
window.settings_changed.connect(lambda cfg: emitted.append(cfg))

window.cb_palm.setChecked(False)
window.rgb_slider.setValue(42)
window.android_checkboxes["wifi"].setChecked(False)
window.ai_checkboxes["Grok"].setChecked(False)
window._save_and_sync()
app.processEvents()

config_path = Path(window.config_path)
expected_path = Path(os.environ["HOME"]) / ".overpulse_settings.json"
if config_path != expected_path:
    raise SystemExit(f"FAIL: unexpected config path {config_path}, expected {expected_path}")
if not config_path.is_file():
    raise SystemExit(f"FAIL: settings file was not saved at {config_path}")

saved = json.loads(config_path.read_text(encoding="utf-8"))
checks = [
    ("palm rejection saved", saved["palm_parchment_rejection"] is False),
    ("RGB intensity saved", saved["rgb_intensity"] == 42),
    ("Wi-Fi toggle saved", saved["android_toggles"]["wifi"] is False),
    ("Grok model toggle saved", saved["ai_models"]["Grok"] is False),
    ("defaults preserved", saved["touch_enabled"] is True and saved["hinge_depth"] == 65),
    ("signal emitted", len(emitted) == 1 and emitted[0] == window.config),
    ("dirty flag cleared", window._dirty is False),
    ("config mode 0644", (config_path.stat().st_mode & 0o777) == 0o644),
    ("temporary files cleaned up", not list(config_path.parent.glob(".overpulse_settings.*.tmp"))),
]
for label, ok in checks:
    if not ok:
        raise SystemExit(f"FAIL: {label}")

reloaded = settings.OverPulseMainSettingsWindow()
if reloaded.config["rgb_intensity"] != 42:
    raise SystemExit("FAIL: reloaded settings do not include RGB intensity")
if reloaded.cb_palm.isChecked() is not False or reloaded.android_checkboxes["wifi"].isChecked() is not False:
    raise SystemExit("FAIL: reloaded settings do not restore saved toggles")


class DummyShell:
    pass


shell = DummyShell()
attached = settings.set_as_main_settings(shell)
if shell.settings_window is not attached or not callable(shell.open_settings):
    raise SystemExit("FAIL: set_as_main_settings did not attach window to shell")

attached.close()
reloaded.close()
window.close()
print("ok    Apply & Sync saves atomic settings and reloads them")
print("ok    set_as_main_settings attaches the window without an event loop")
print("result: 3 passed, 0 failed")
PY
