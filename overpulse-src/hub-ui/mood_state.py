"""Shared mood lock-screen state, normalization, and actions.

This module is the single source of truth for the mood lock-screen config.
The Hub UI server and the overpulse-mood-drawer CLI both call it so they
normalize data and apply drawer actions in the same way.
"""
import copy
import json
import os
import sys
import tempfile
from pathlib import Path

SCHEMA = "overpulse-mood-lock-v1"
DEFAULT_WAVE = [
    44, 28, 49, 46, 16, 42, 43, 30, 39, 36,
    34, 48, 46, 26, 56, 62, 41, 68, 63, 72,
]
DEFAULT_MOMENTS = [
    {"label": "Morning", "value": "Calm"},
    {"label": "Focus", "value": "Steady"},
    {"label": "Evening", "value": "Low"},
]
DEFAULT_DRAWER = {"state": "docked", "side": "right", "swipe_to_dismiss": True}
DEFAULT_MOOD_LOCK = {
    "schema": SCHEMA,
    "locked": True,
    "mood": 57,
    "app_index": 0,
    "wave": list(DEFAULT_WAVE),
    "moments": copy.deepcopy(DEFAULT_MOMENTS),
    "drawer": dict(DEFAULT_DRAWER),
}
MOOD_MIN = 10
MOOD_MAX = 99
WAVE_MIN = 0
WAVE_MAX = 100
WAVE_LENGTH = 20
MOMENTS_LIMIT = 3
DRAWER_STATES = ("docked", "open")
DRAWER_SIDES = ("left", "right")


class MoodStateError(ValueError):
    """Raised when a mood control request is invalid."""


def _clamp_int(value, default, low, high):
    try:
        number = int(value)
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


def normalize_wave(wave):
    if not isinstance(wave, list) or not wave:
        return list(DEFAULT_WAVE)
    cleaned = []
    for value in wave[-WAVE_LENGTH:]:
        try:
            cleaned.append(max(WAVE_MIN, min(WAVE_MAX, int(value))))
        except (TypeError, ValueError):
            cleaned.append(50)
    while len(cleaned) < WAVE_LENGTH:
        cleaned.insert(0, cleaned[0])
    return cleaned


def normalize_moments(moments):
    if not isinstance(moments, list):
        return []
    cleaned = []
    for item in moments[:MOMENTS_LIMIT]:
        if isinstance(item, dict):
            entry = copy.deepcopy(item)
            label = entry.get("label", entry.get("name", "Moment"))
            value = entry.get("value", entry.get("mood", ""))
            entry["label"] = "" if label is None else str(label)[:120]
            entry["value"] = "" if value is None else str(value)[:120]
            cleaned.append(entry)
        else:
            cleaned.append({"label": "" if item is None else str(item)[:120], "value": ""})
    return cleaned


def normalize_mood_lock(raw):
    data = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    # The API envelope owns "ok"; a config file must never override it.
    data.pop("ok", None)
    data["schema"] = SCHEMA
    data["locked"] = bool(data.get("locked", True))
    data["mood"] = _clamp_int(data.get("mood", 57), 57, MOOD_MIN, MOOD_MAX)
    data["app_index"] = max(0, _clamp_int(data.get("app_index", 0), 0, 0, 10**9))
    data["wave"] = normalize_wave(data.get("wave"))
    data["moments"] = normalize_moments(data.get("moments"))
    drawer = data.get("drawer")
    drawer = copy.deepcopy(drawer) if isinstance(drawer, dict) else {}
    state = drawer.get("state", "docked")
    drawer["state"] = state if state in DRAWER_STATES else "docked"
    side = drawer.get("side", "right")
    drawer["side"] = side if side in DRAWER_SIDES else "right"
    drawer["swipe_to_dismiss"] = bool(drawer.get("swipe_to_dismiss", True))
    data["drawer"] = drawer
    return data


def collect_mood_lock_state(data):
    payload = normalize_mood_lock(data)
    payload.pop("ok", None)
    payload["ok"] = True
    return payload


def load_mood_lock(paths, reader=None):
    for path in paths:
        path = Path(path)
        if not path.exists():
            continue
        try:
            loaded = reader(path) if reader is not None else json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(loaded, dict):
            return normalize_mood_lock(loaded)
    return normalize_mood_lock({})


def save_mood_lock(path, data):
    path = Path(path)
    payload = normalize_mood_lock(data)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp_", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)
            handle.write("\n")
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    return payload


def _first(payload, keys):
    for key in keys:
        if key in payload:
            return payload[key]
    return None


def _parse_mood(value):
    if isinstance(value, bool):
        raise MoodStateError("mood must be an integer")
    try:
        mood = int(value)
    except (TypeError, ValueError):
        raise MoodStateError("mood must be an integer")
    return max(MOOD_MIN, min(MOOD_MAX, mood))


def _parse_wave(value):
    if isinstance(value, str):
        text = value.strip()
        if not text:
            raise MoodStateError("wave must be a list of numbers")
        try:
            parsed = json.loads(text)
        except json.JSONDecodeError:
            parsed = [part.strip() for part in text.replace(" ", ",").split(",") if part.strip()]
        value = parsed
    if not isinstance(value, list):
        raise MoodStateError("wave must be a list of numbers")
    if not value:
        raise MoodStateError("wave must not be empty")
    return normalize_wave(value)


def _parse_moments(value):
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return []
        try:
            value = json.loads(text)
        except json.JSONDecodeError:
            items = []
            for part in text.replace(";", ",").split(","):
                part = part.strip()
                if not part:
                    continue
                if "=" in part:
                    label, mood_value = part.split("=", 1)
                    items.append({"label": label.strip(), "value": mood_value.strip()})
                else:
                    items.append(part)
            value = items
    if not isinstance(value, list):
        raise MoodStateError("moments must be a list")
    return normalize_moments(value)


def apply_set(data, incoming):
    if not isinstance(incoming, dict):
        raise MoodStateError("set requires an object")
    data = normalize_mood_lock(data)
    if "mood" in incoming or "score" in incoming:
        data["mood"] = _parse_mood(incoming.get("mood", incoming.get("score")))
    if "wave" in incoming or "values" in incoming:
        data["wave"] = _parse_wave(incoming.get("wave", incoming.get("values")))
    if "moments" in incoming or "items" in incoming:
        data["moments"] = _parse_moments(incoming.get("moments", incoming.get("items")))
    return normalize_mood_lock(data)


def apply_action(data, action="status", payload=None):
    payload = payload if isinstance(payload, dict) else {}
    action = str(action or "status").strip().lower()
    data = normalize_mood_lock(data)

    if action in ("", "status"):
        if any(key in payload for key in ("mood", "score", "wave", "values", "moments", "items")):
            return apply_set(data, payload)
        return data
    if action == "open":
        data["drawer"]["state"] = "open"
    elif action in ("dock", "dismiss", "close"):
        data["drawer"]["state"] = "docked"
    elif action == "toggle":
        data["drawer"]["state"] = "docked" if data["drawer"]["state"] == "open" else "open"
    elif action == "set-state":
        state = payload.get("state")
        if state is None and isinstance(payload.get("drawer"), dict):
            state = payload["drawer"].get("state")
        if state not in DRAWER_STATES:
            raise MoodStateError("state must be docked or open")
        data["drawer"]["state"] = state
    elif action in ("set-mood", "mood", "score"):
        value = _first(payload, ("mood", "score", "value"))
        if value is None:
            raise MoodStateError("mood is required")
        data["mood"] = _parse_mood(value)
    elif action in ("set-wave", "wave"):
        value = _first(payload, ("wave", "values", "value"))
        if value is None:
            raise MoodStateError("wave is required")
        data["wave"] = _parse_wave(value)
    elif action in ("set-moments", "moments"):
        value = _first(payload, ("moments", "items", "value"))
        if value is None:
            raise MoodStateError("moments is required")
        data["moments"] = _parse_moments(value)
    elif action == "set":
        if "config" in payload:
            incoming = payload.get("config")
            if not isinstance(incoming, dict):
                raise MoodStateError("config must be an object")
        else:
            incoming = payload
        data = apply_set(data, incoming)
    else:
        raise MoodStateError("Unknown mood action")
    return normalize_mood_lock(data)


def cli_main(argv, default_path=None):
    args = list(argv or [])
    cmd = (args[0] if args else "status").strip().lower()
    rest = args[1:]
    raw_path = default_path or os.environ.get("OVERPULSE_MOOD_JSON") or (Path.home() / ".config/overpulse/mood-lockscreen.json")
    path = Path(raw_path).expanduser()

    existing = {}
    if path.exists():
        try:
            existing = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            existing = {}
    data = normalize_mood_lock(existing)
    mutated = (not path.exists()) or (existing != data)

    def save():
        nonlocal data
        data = save_mood_lock(path, data)

    if cmd == "status":
        if mutated:
            save()
        print(data["drawer"]["state"])
    elif cmd == "json":
        if mutated:
            save()
        print(json.dumps(data))
    elif cmd == "open":
        data["drawer"]["state"] = "open"
        save()
        print("open")
    elif cmd in ("dock", "dismiss", "close"):
        data["drawer"]["state"] = "docked"
        save()
        print("docked")
    elif cmd == "toggle":
        data["drawer"]["state"] = "docked" if data["drawer"]["state"] == "open" else "open"
        save()
        print(data["drawer"]["state"])
    elif cmd == "set-state":
        if not rest or rest[0] not in DRAWER_STATES:
            raise SystemExit("set-state requires 'docked' or 'open'")
        data["drawer"]["state"] = rest[0]
        save()
        print(rest[0])
    elif cmd in ("set-mood", "mood", "score"):
        if not rest:
            raise SystemExit("set-mood requires a score")
        try:
            data = apply_action(data, "set-mood", {"mood": rest[0]})
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(data["mood"])
    elif cmd in ("set-wave", "wave"):
        if not rest:
            raise SystemExit("set-wave requires a list of numbers")
        try:
            data = apply_action(data, "set-wave", {"wave": " ".join(rest)})
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(json.dumps(data["wave"]))
    elif cmd in ("set-moments", "moments"):
        if not rest:
            raise SystemExit("set-moments requires a JSON list or label=value pairs")
        try:
            data = apply_action(data, "set-moments", {"moments": " ".join(rest)})
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(json.dumps(data["moments"]))
    elif cmd == "set":
        if not rest:
            raise SystemExit("set requires a JSON object")
        try:
            payload = json.loads(" ".join(rest))
        except json.JSONDecodeError as error:
            raise SystemExit(f"set requires valid JSON: {error}")
        if not isinstance(payload, dict):
            raise SystemExit("set requires a JSON object")
        try:
            data = apply_action(data, "set", payload)
        except MoodStateError as error:
            raise SystemExit(str(error))
        save()
        print(json.dumps(data))
    else:
        raise SystemExit(
            "Usage: overpulse-mood-drawer status|json|open|dock|toggle|"
            "set-state <docked|open>|set-mood <score>|set-wave <v1,v2,...>|"
            "set-moments <json|label=value,...>|set <json>"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(cli_main(sys.argv[1:]))
