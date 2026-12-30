#!/usr/bin/env python3
"""Private password-protected Live Control Panel for GoldBot MT5 on Linux VPS."""

from __future__ import annotations

import base64
import csv
import glob
import hashlib
import hmac
import html
import http.cookies
import json
import mimetypes
import os
import secrets
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Dict, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent
DASHBOARD_DIR = REPO_ROOT / "dashboard"
MT5_CONFIG_DIR = SCRIPT_DIR / "mt5_config"
ENV_FILE = SCRIPT_DIR / ".env"
ALERTS_CONFIG_FILE = SCRIPT_DIR / "alerts_config.json"
WEBPUSH_CONFIG_FILE = SCRIPT_DIR / "webpush_config.json"
WEBPUSH_SUBS_FILE = SCRIPT_DIR / "webpush_subs.json"

ALERTS_LOCK = threading.Lock()
PUSH_LOCK = threading.Lock()
RECENT_ALERTS: list[dict] = []
ALERT_SEQ = 0

PUBLIC_PWA_PATHS = {
    "/manifest.json",
    "/sw.js",
    "/icon.svg",
    "/icon-192.png",
    "/icon-512.png",
    "/apple-touch-icon.png",
}

try:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from py_vapid import Vapid
    from pywebpush import WebPushException, webpush

    WEBPUSH_AVAILABLE = True
except Exception:
    WEBPUSH_AVAILABLE = False

if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))


def load_env(path: Path) -> Dict[str, str]:
    env: Dict[str, str] = {}
    if not path.exists():
        return env
    for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip().strip('"').strip("'")
    return env


def get_credentials() -> Tuple[str, str]:
    env = load_env(ENV_FILE)
    user = os.environ.get("PANEL_USER") or env.get("VNC_USER") or "goldbot"
    pw = os.environ.get("PANEL_PASSWORD") or env.get("VNC_PASSWORD") or ""
    return user, pw


_FIND_FIRST_LOCK = threading.Lock()
_FIND_FIRST_CACHE: dict[str, Tuple[str, float]] = {}


def find_first(pattern: str) -> str | None:
    now = time.time()
    with _FIND_FIRST_LOCK:
        cached = _FIND_FIRST_CACHE.get(pattern)
        if cached and (now - cached[1]) < 60.0 and os.path.exists(cached[0]):
            return cached[0]

    target_suffix = pattern.replace("**/", "").replace("\\", "/")
    if not MT5_CONFIG_DIR.exists():
        return None
    for dirpath, _dirnames, filenames in os.walk(MT5_CONFIG_DIR):
        for fname in filenames:
            full = os.path.join(dirpath, fname)
            if full.replace("\\", "/").endswith(target_suffix):
                with _FIND_FIRST_LOCK:
                    _FIND_FIRST_CACHE[pattern] = (full, time.time())
                return full
    return None


_LIVE_SNAPSHOT_LOCK = threading.Lock()
_LIVE_SNAPSHOT_CACHE: dict[str, object] = {"mtime_ns": 0, "raw": b"", "data": None}


def read_live_status_snapshot() -> Tuple[bytes, dict, int] | None:
    live_file = find_first("**/Common/Files/GoldBot/live_status.json")
    if not live_file or not os.path.exists(live_file):
        return None
    try:
        st = os.stat(live_file)
    except OSError:
        return None

    with _LIVE_SNAPSHOT_LOCK:
        cached_ns = int(_LIVE_SNAPSHOT_CACHE.get("mtime_ns") or 0)
        cached_raw = bytes(_LIVE_SNAPSHOT_CACHE.get("raw") or b"")
        cached_data = _LIVE_SNAPSHOT_CACHE.get("data")
        if st.st_mtime_ns == cached_ns and cached_raw and isinstance(cached_data, dict):
            return cached_raw, cached_data, cached_ns

    for attempt in range(2):
        try:
            raw = Path(live_file).read_bytes()
            if raw.strip():
                parsed = json.loads(raw.decode("utf-8", errors="ignore"))
                if isinstance(parsed, dict):
                    now_ns = os.stat(live_file).st_mtime_ns
                    with _LIVE_SNAPSHOT_LOCK:
                        _LIVE_SNAPSHOT_CACHE["mtime_ns"] = now_ns
                        _LIVE_SNAPSHOT_CACHE["raw"] = raw
                        _LIVE_SNAPSHOT_CACHE["data"] = parsed
                    return raw, parsed, now_ns
        except Exception:
            pass
        if attempt == 0:
            time.sleep(0.025)

    with _LIVE_SNAPSHOT_LOCK:
        fallback_raw = bytes(_LIVE_SNAPSHOT_CACHE.get("raw") or b"")
        fallback_data = _LIVE_SNAPSHOT_CACHE.get("data")
        fallback_ns = int(_LIVE_SNAPSHOT_CACHE.get("mtime_ns") or 0)
        if fallback_raw and isinstance(fallback_data, dict):
            return fallback_raw, fallback_data, fallback_ns
    return None


_CONTAINER_STATUS_LOCK = threading.Lock()
_CONTAINER_STATUS_CACHE: dict[str, object] = {"value": "", "ts": 0.0}


def get_container_status() -> str:
    now = time.time()
    with _CONTAINER_STATUS_LOCK:
        cached_val = str(_CONTAINER_STATUS_CACHE.get("value") or "")
        cached_ts = float(_CONTAINER_STATUS_CACHE.get("ts") or 0.0)
        if cached_val and (now - cached_ts) < 15.0:
            return cached_val

    try:
        res = subprocess.run(
            ["docker", "ps", "-a", "--filter", "name=^goldbot-mt5$", "--format", "{{.Status}}"],
            capture_output=True,
            text=True,
            timeout=12,
        )
        out = res.stdout.strip()
        val = out if out else "Not Found"
        with _CONTAINER_STATUS_LOCK:
            _CONTAINER_STATUS_CACHE["value"] = val
            _CONTAINER_STATUS_CACHE["ts"] = time.time()
        return val
    except Exception:
        with _CONTAINER_STATUS_LOCK:
            prev = str(_CONTAINER_STATUS_CACHE.get("value") or "")
        return prev if prev else "Checking..."


def run_shell(cmd: list[str], timeout: int = 120) -> Tuple[bool, str]:
    try:
        res = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True, timeout=timeout)
        output = (res.stdout + "\n" + res.stderr).strip()
        return res.returncode == 0, output[-4000:]
    except Exception as exc:
        return False, str(exc)


def load_alerts_config() -> dict:
    with ALERTS_LOCK:
        if ALERTS_CONFIG_FILE.exists():
            try:
                cfg = json.loads(ALERTS_CONFIG_FILE.read_text(encoding="utf-8"))
                if cfg.get("topic"):
                    return {
                        "enabled": bool(cfg.get("enabled", True)),
                        "topic": str(cfg["topic"]).strip(),
                        "server": str(cfg.get("server", "https://ntfy.sh")).rstrip("/"),
                    }
            except Exception:
                pass
        cfg = {
            "enabled": True,
            "topic": f"goldbot-863589-{secrets.token_hex(4)}",
            "server": "https://ntfy.sh",
        }
        ALERTS_CONFIG_FILE.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
        try:
            os.chmod(ALERTS_CONFIG_FILE, 0o600)
        except Exception:
            pass
        return cfg


def save_alerts_config(enabled: bool, topic: str, server: str = "https://ntfy.sh") -> dict:
    clean_topic = "".join(ch for ch in topic.strip() if ch.isalnum() or ch in ("-", "_"))[:64]
    if not clean_topic:
        clean_topic = f"goldbot-863589-{secrets.token_hex(4)}"
    cfg = {
        "enabled": bool(enabled),
        "topic": clean_topic,
        "server": server.rstrip("/") or "https://ntfy.sh",
    }
    with ALERTS_LOCK:
        ALERTS_CONFIG_FILE.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
        try:
            os.chmod(ALERTS_CONFIG_FILE, 0o600)
        except Exception:
            pass
    return cfg


def record_alert(kind: str, title: str, message: str) -> None:
    global ALERT_SEQ
    with ALERTS_LOCK:
        ALERT_SEQ += 1
        RECENT_ALERTS.insert(
            0,
            {
                "id": ALERT_SEQ,
                "kind": kind,
                "title": title,
                "message": message,
                "time": datetime.now(timezone.utc).strftime("%H:%M:%S UTC"),
            },
        )
        del RECENT_ALERTS[20:]


def send_ntfy(title_ascii: str, body_utf8: str, priority: str = "default", tags: str = "bell") -> Tuple[bool, str]:
    cfg = load_alerts_config()
    if not cfg.get("enabled"):
        return False, "التنبيهات معطلة حالياً."
    url = f"{cfg['server']}/{cfg['topic']}"
    last_err = "Unknown error"
    for attempt in range(3):
        try:
            req = urllib.request.Request(
                url,
                data=body_utf8.encode("utf-8"),
                method="POST",
                headers={
                    "Title": title_ascii,
                    "Priority": priority,
                    "Tags": tags,
                },
            )
            with urllib.request.urlopen(req, timeout=15) as resp:
                if 200 <= resp.status < 300:
                    return True, f"تم إرسال الإشعار بنجاح إلى قناة {cfg['topic']}"
                last_err = f"HTTP {resp.status}"
        except Exception as exc:
            last_err = str(exc)
        if attempt < 2:
            time.sleep(2)
    return False, last_err


def load_vapid_keys() -> dict | None:
    if not WEBPUSH_AVAILABLE:
        return None
    with PUSH_LOCK:
        if WEBPUSH_CONFIG_FILE.exists():
            try:
                cfg = json.loads(WEBPUSH_CONFIG_FILE.read_text(encoding="utf-8"))
                if cfg.get("private_pem") and cfg.get("public_key"):
                    return cfg
            except Exception:
                pass
        priv_key = ec.generate_private_key(ec.SECP256R1())
        priv_pem = priv_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=serialization.NoEncryption(),
        ).decode("utf-8")
        pub_bytes = priv_key.public_key().public_bytes(
            encoding=serialization.Encoding.X962,
            format=serialization.PublicFormat.UncompressedPoint,
        )
        pub_b64 = base64.urlsafe_b64encode(pub_bytes).rstrip(b"=").decode("ascii")
        cfg = {
            "public_key": pub_b64,
            "private_pem": priv_pem,
            "subject": "mailto:alerts@goldbot-mt5.com",
        }
        WEBPUSH_CONFIG_FILE.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
        try:
            os.chmod(WEBPUSH_CONFIG_FILE, 0o600)
        except Exception:
            pass
        return cfg


def load_push_subs() -> list[dict]:
    with PUSH_LOCK:
        if not WEBPUSH_SUBS_FILE.exists():
            return []
        try:
            data = json.loads(WEBPUSH_SUBS_FILE.read_text(encoding="utf-8"))
            return data if isinstance(data, list) else []
        except Exception:
            return []


def _write_push_subs(subs: list[dict]) -> None:
    WEBPUSH_SUBS_FILE.write_text(json.dumps(subs, indent=2), encoding="utf-8")
    try:
        os.chmod(WEBPUSH_SUBS_FILE, 0o600)
    except Exception:
        pass


def save_push_sub(sub: dict) -> int:
    endpoint = str(sub.get("endpoint") or "").strip()
    keys = sub.get("keys") or {}
    if not endpoint or not keys.get("p256dh") or not keys.get("auth"):
        raise ValueError("Invalid PushSubscription payload")
    clean = {
        "endpoint": endpoint,
        "keys": {
            "p256dh": str(keys["p256dh"]),
            "auth": str(keys["auth"]),
        },
        "added_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
    }
    with PUSH_LOCK:
        subs = []
        if WEBPUSH_SUBS_FILE.exists():
            try:
                raw = json.loads(WEBPUSH_SUBS_FILE.read_text(encoding="utf-8"))
                if isinstance(raw, list):
                    subs = [s for s in raw if s.get("endpoint") != endpoint]
            except Exception:
                subs = []
        subs.append(clean)
        _write_push_subs(subs)
        return len(subs)


def remove_push_sub(endpoint: str) -> int:
    with PUSH_LOCK:
        subs = []
        if WEBPUSH_SUBS_FILE.exists():
            try:
                raw = json.loads(WEBPUSH_SUBS_FILE.read_text(encoding="utf-8"))
                if isinstance(raw, list):
                    subs = [s for s in raw if s.get("endpoint") != endpoint]
            except Exception:
                subs = []
        _write_push_subs(subs)
        return len(subs)


def send_webpush(title: str, body: str, tag: str = "goldbot-alert", url: str = "/?tab=live") -> Tuple[bool, str]:
    if not WEBPUSH_AVAILABLE:
        return False, "مكتبة pywebpush غير مثبتة بعد — شغّل setup_https_pwa.sh"
    vapid = load_vapid_keys()
    if not vapid:
        return False, "تعذر تحميل مفاتيح VAPID"
    subs = load_push_subs()
    if not subs:
        return False, "لا يوجد أي جهاز مشترك في إشعارات التطبيق بعد."

    payload = json.dumps({"title": title, "body": body, "tag": tag, "url": url}, ensure_ascii=False)
    try:
        vapid_obj = Vapid.from_pem(vapid["private_pem"].encode("utf-8"))
    except Exception as exc:
        return False, f"تعذر قراءة مفتاح VAPID: {exc}"
    subject = str(vapid.get("subject") or "mailto:alerts@goldbot-mt5.com")
    if subject.endswith(".local"):
        subject = "mailto:alerts@goldbot-mt5.com"

    sent = 0
    expired: set[str] = set()
    last_err = ""

    for sub in subs:
        ep = sub.get("endpoint", "")
        sub_info = {"endpoint": ep, "keys": sub.get("keys", {})}
        delivered = False
        for attempt in range(2):
            try:
                webpush(
                    subscription_info=sub_info,
                    data=payload,
                    vapid_private_key=vapid_obj,
                    vapid_claims={"sub": subject},
                    headers={"Urgency": "high"},
                    ttl=300,
                    timeout=15,
                )
                delivered = True
                break
            except WebPushException as exc:
                status = getattr(getattr(exc, "response", None), "status_code", None)
                if status in (404, 410):
                    expired.add(ep)
                    break
                last_err = str(exc)
            except Exception as exc:
                last_err = str(exc)
            if attempt == 0:
                time.sleep(1.0)
        if delivered:
            sent += 1

    if expired:
        for ep in expired:
            remove_push_sub(ep)

    if sent > 0:
        return True, f"تم إرسال الإشعار المباشر بنجاح إلى {sent} جهاز (Apple/Web Push)."
    return False, last_err or "تعذر الإرسال إلى الأجهزة المشتركة."


def _dispatch_notifications(
    push_title: str,
    ntfy_title: str,
    body: str,
    tag: str,
    ntfy_tags: str = "bell",
) -> None:
    """Deliver Apple/Web Push immediately and fire optional ntfy asynchronously so nothing blocks."""
    send_webpush(push_title, body, tag=tag)
    threading.Thread(
        target=send_ntfy,
        args=(ntfy_title, body, "high", ntfy_tags),
        daemon=True,
    ).start()


def _trade_alert_watcher() -> None:
    seen_open: dict[str, dict] = {}
    breakeven_notified: set[str] = set()
    seen_closed = 0
    seeded = False

    cached_csv_file: str | None = None
    last_live_mtime_ns = 0
    last_csv_mtime = 0.0
    live_data: dict = {}

    while True:
        try:
            cached_csv_file = find_first("**/Common/Files/GoldBot/trades_log.csv")

            live_changed = False
            snap = read_live_status_snapshot()
            if snap is not None:
                _raw, snap_data, mt_ns = snap
                if mt_ns != last_live_mtime_ns or not seeded:
                    last_live_mtime_ns = mt_ns
                    live_data = snap_data
                    live_changed = True

            csv_changed = False
            closed_rows: list[dict] = []
            if cached_csv_file and os.path.exists(cached_csv_file):
                cmt = os.path.getmtime(cached_csv_file)
                if cmt != last_csv_mtime or not seeded:
                    last_csv_mtime = cmt
                    with open(cached_csv_file, "r", encoding="utf-8-sig", errors="ignore", newline="") as f:
                        closed_rows = list(csv.DictReader(f))
                    csv_changed = True

            positions = live_data.get("open_positions", []) if isinstance(live_data, dict) else []
            current_tickets = {str(p.get("ticket")): p for p in positions if p.get("ticket") is not None}

            if not seeded:
                seen_open = dict(current_tickets)
                for tkt, pos in current_tickets.items():
                    d = str(pos.get("direction", "")).upper()
                    op = float(pos.get("open_price") or 0.0)
                    sl = float(pos.get("sl") or 0.0)
                    if (d == "BUY" and sl >= op > 0) or (d == "SELL" and 0 < sl <= op):
                        breakeven_notified.add(tkt)
                seen_closed = len(closed_rows)
                seeded = True
                time.sleep(1)
                continue

            if live_changed:
                # 1. Detect newly opened positions
                for tkt, pos in current_tickets.items():
                    if tkt not in seen_open:
                        direction = pos.get("direction", "?")
                        sym = pos.get("symbol", "XAUUSD")
                        lots = pos.get("lots", 0)
                        entry = pos.get("open_price", 0)
                        sl = pos.get("sl", 0)
                        tp = pos.get("tp", 0)
                        strat = live_data.get("strategy", "")
                        tf = str(pos.get("timeframe") or live_data.get("timeframe", "")).replace("PERIOD_", "").strip()
                        tf_tag = f" ({tf})" if tf else ""
                        body = (
                            f"🟢 فتح صفقة جديدة #{tkt}\n"
                            f"{sym}{tf_tag} | {direction} | اللوت: {lots}\n"
                            f"الدخول: {entry} | SL: {sl} | TP: {tp}\n"
                            f"الاستراتيجية: {strat}"
                        )
                        record_alert("open", f"فتح صفقة {direction} {sym}{tf_tag}", body)
                        _dispatch_notifications(
                            f"🟢 GoldBot: فتح {direction} {sym}{tf_tag}",
                            f"GoldBot: Open {direction} {sym}{tf_tag}",
                            body,
                            tag=f"open-{tkt}",
                            ntfy_tags="chart_with_upwards_trend",
                        )
                    else:
                        # 2. Detect Breakeven lock-in (SL moved past entry into profit)
                        if tkt not in breakeven_notified:
                            d = str(pos.get("direction", "")).upper()
                            op = float(pos.get("open_price") or 0.0)
                            sl = float(pos.get("sl") or 0.0)
                            pnl = float(pos.get("profit") or 0.0)
                            secured = (d == "BUY" and sl >= op > 0) or (d == "SELL" and 0 < sl <= op)
                            if secured:
                                breakeven_notified.add(tkt)
                                sym = pos.get("symbol", "XAUUSD")
                                tf = str(pos.get("timeframe") or "").replace("PERIOD_", "").strip()
                                tf_tag = f" ({tf})" if tf else ""
                                body = (
                                    f"🛡️ تم تأمين الصفقة #{tkt} (بدون خسارة!)\n"
                                    f"{sym}{tf_tag} | {d} | الدخول: {op} ← الستوب الجديد: {sl}\n"
                                    f"الربح العائم الآن: {pnl:+.2f}$"
                                )
                                record_alert("info", f"🛡️ تأمين صفقة {d} {sym}{tf_tag}", body)
                                _dispatch_notifications(
                                    f"🛡️ GoldBot: تم تأمين {d} {sym}{tf_tag}",
                                    f"GoldBot: Breakeven {d} {sym}{tf_tag}",
                                    body,
                                    tag=f"be-{tkt}",
                                    ntfy_tags="shield",
                                )

                # Update open snapshot & prune closed tickets
                seen_open = dict(current_tickets)
                breakeven_notified = {t for t in breakeven_notified if t in current_tickets}

            if csv_changed:
                # 3. Detect newly closed trades with accurate labels & entry/exit prices
                if len(closed_rows) < seen_closed:
                    seen_closed = len(closed_rows)
                if len(closed_rows) > seen_closed:
                    new_rows = closed_rows[seen_closed:]
                    seen_closed = len(closed_rows)
                    bal = live_data.get("balance", "-")
                    for row in new_rows:
                        reason = str(row.get("exit_reason", "Closed")).strip()
                        pnl_str = str(row.get("pnl", "0")).strip()
                        try:
                            pnl_val = float(pnl_str)
                        except Exception:
                            pnl_val = 0.0
                        sym = row.get("symbol", "XAUUSD")
                        direction = row.get("direction", "?")
                        entry_px = row.get("entry_price", "-")
                        exit_px = row.get("exit_price", "-")
                        lots_val = row.get("lots", "-")
                        strat_str = str(row.get("strategy", "")).strip().lower()
                        row_tf = ""
                        for suf in ("m1", "m5", "m15", "m30", "h1", "h4", "d1"):
                            if strat_str.endswith(f"_{suf}"):
                                row_tf = suf.upper()
                                break
                        tf_tag = f" ({row_tf})" if row_tf else ""
                        if reason == "TP":
                            icon = "🎯"
                            lbl = "هدف TP"
                            ascii_title = f"GoldBot: TP HIT {sym}{tf_tag} {pnl_val:+.2f}$"
                            tag = "trophy"
                        elif pnl_val > 0 and reason == "SL":
                            icon = "🛡️"
                            lbl = "ربح (تأمين / وقف متحرك)"
                            ascii_title = f"GoldBot: TRAIL PROFIT {sym}{tf_tag} {pnl_val:+.2f}$"
                            tag = "shield"
                        elif pnl_val > 0:
                            icon = "🎯"
                            lbl = f"ربح ({reason})"
                            ascii_title = f"GoldBot: PROFIT {sym}{tf_tag} {pnl_val:+.2f}$"
                            tag = "trophy"
                        else:
                            icon = "🛑"
                            lbl = "وقف خسارة SL" if reason == "SL" else f"خسارة ({reason})"
                            ascii_title = f"GoldBot: LOSS {sym}{tf_tag} {pnl_val:+.2f}$"
                            tag = "warning"
                        body = (
                            f"{icon} إغلاق صفقة — {lbl}\n"
                            f"{sym}{tf_tag} | {direction} | اللوت: {lots_val}\n"
                            f"السعر: {entry_px} ← {exit_px}\n"
                            f"النتيجة: {pnl_val:+.2f}$ | الرصيد: {bal}$"
                        )
                        record_alert("win" if pnl_val > 0 else "loss", f"{icon} {lbl}{tf_tag}", body)
                        _dispatch_notifications(
                            f"{icon} GoldBot{tf_tag}: {lbl} ({pnl_val:+.2f}$)",
                            ascii_title,
                            body,
                            tag=f"close-{row.get('ticket', '')}",
                            ntfy_tags=tag,
                        )
        except Exception:
            pass
        time.sleep(1)


_RELAUNCH_LOCK = threading.Lock()
_LAST_RELAUNCH_TS = 0.0


def _relaunch_mt5_with_ini(ini_filename: str) -> Tuple[bool, str]:
    global _LAST_RELAUNCH_TS
    with _RELAUNCH_LOCK:
        _LAST_RELAUNCH_TS = time.time()
    subprocess.run(
        ["docker", "exec", "-u", "abc", "goldbot-mt5", "pkill", "-f", "terminal64.exe"],
        capture_output=True,
        timeout=10,
    )
    time.sleep(3)
    return run_shell(
        [
            "docker", "exec", "-d",
            "-u", "abc",
            "-e", "HOME=/config",
            "-e", "WINEPREFIX=/config/.wine",
            "-e", "DISPLAY=:1",
            "-w", "/config/.wine/drive_c/Program Files/MetaTrader 5",
            "goldbot-mt5",
            "wine", "terminal64.exe", f"/config:Z:\\\\config\\\\{ini_filename}",
        ],
        timeout=20,
    )


def _mt5_auto_recovery_watchdog() -> None:
    """Automatically re-attach GoldBot_EA if Docker/MT5 restarts and live_status.json goes stale."""
    time.sleep(90)
    awaiting_recovery = False
    while True:
        try:
            attach_ini = MT5_CONFIG_DIR / "goldbot_attach.ini"
            if attach_ini.exists():
                live_file = find_first("**/Common/Files/GoldBot/live_status.json")
                if live_file and os.path.exists(live_file):
                    age = time.time() - os.path.getmtime(live_file)
                    if awaiting_recovery and age < 60:
                        awaiting_recovery = False
                        body = "✅ تم استعادة اتصال MT5 والإكسبرت بنجاح وعاد السعر للعمل تلقائياً!"
                        record_alert("info", "✅ استعادة MT5 بنجاح", body)
                        _dispatch_notifications(
                            "✅ GoldBot: عاد البوت للعمل",
                            "GoldBot: MT5 Recovered",
                            body,
                            tag="mt5-recovered",
                            ntfy_tags="white_check_mark",
                        )
                    elif age > 240:
                        with _RELAUNCH_LOCK:
                            since_last = time.time() - _LAST_RELAUNCH_TS
                        status = get_container_status()
                        if status.startswith("Up") and since_last > 600:
                            awaiting_recovery = True
                            ok, _out = _relaunch_mt5_with_ini("goldbot_attach.ini")
                            mins = int(age // 60)
                            body = (
                                f"♻️ توقف تحديث الإكسبرت منذ {mins} دقيقة (غالباً بسبب إعادة تشغيل الحاوية).\n"
                                f"{'تمت إعادة تشغيل MT5 واستعادة الإكسبرت تلقائياً (يحتاج ~3 دقائق للإقلاع).' if ok else 'تعذرت إعادة التشغيل التلقائي — راجع السيرفر.'}"
                            )
                            record_alert("info", "♻️ استعادة تلقائية لـ MT5", body)
                            _dispatch_notifications(
                                "♻️ GoldBot: استعادة MT5 تلقائياً",
                                "GoldBot: Auto-Recovering MT5",
                                body,
                                tag="mt5-recovering",
                                ntfy_tags="arrows_counterclockwise",
                            )
        except Exception:
            pass
        time.sleep(30)


SESSION_COOKIE_NAME = "goldbot_session"
SESSION_MAX_AGE = 180 * 24 * 3600  # 180 days


def _make_session_token(user: str, pw: str, ttl_seconds: int = SESSION_MAX_AGE) -> str:
    exp_ts = int(time.time()) + ttl_seconds
    payload = f"{user}:{exp_ts}"
    key = hashlib.sha256(f"goldbot-session-v1:{user}:{pw}".encode("utf-8")).digest()
    sig = hmac.new(key, payload.encode("utf-8"), hashlib.sha256).hexdigest()
    return base64.urlsafe_b64encode(f"{payload}:{sig}".encode("utf-8")).decode("ascii")


def _verify_session_token(token: str, expected_user: str, expected_pw: str) -> bool:
    if not token or not expected_pw:
        return False
    try:
        decoded = base64.urlsafe_b64decode(token.encode("ascii")).decode("utf-8")
        user, exp_str, sig = decoded.rsplit(":", 2)
        exp_ts = int(exp_str)
    except Exception:
        return False
    if exp_ts <= int(time.time()):
        return False
    if not hmac.compare_digest(user, expected_user):
        return False
    key = hashlib.sha256(f"goldbot-session-v1:{expected_user}:{expected_pw}".encode("utf-8")).digest()
    expected_sig = hmac.new(key, f"{user}:{exp_ts}".encode("utf-8"), hashlib.sha256).hexdigest()
    return hmac.compare_digest(sig, expected_sig)


def _render_login_html(error_msg: str = "", next_url: str = "/?tab=live") -> bytes:
    safe_next = next_url if (next_url.startswith("/") and not next_url.startswith("//")) else "/?tab=live"
    err_block = (
        f'<div class="err" role="alert">{html.escape(error_msg)}</div>'
        if error_msg
        else ""
    )
    page = f"""<!doctype html>
<html lang="ar" dir="rtl">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <meta name="theme-color" content="#0b1020">
  <meta name="apple-mobile-web-app-capable" content="yes">
  <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
  <link rel="manifest" href="/manifest.json">
  <link rel="apple-touch-icon" href="/apple-touch-icon.png">
  <title>تسجيل الدخول — GoldBot MT5</title>
  <style>
    :root {{ color-scheme: dark; }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      min-height: 100dvh;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Tahoma, Arial, sans-serif;
      background: radial-gradient(circle at top, #18223d 0%, #0b1020 65%);
      color: #f3f6ff;
      display: flex;
      justify-content: center;
      align-items: flex-start;
      padding: max(28px, env(safe-area-inset-top)) 16px 32px;
    }}
    .card {{
      width: 100%;
      max-width: 400px;
      background: rgba(17, 24, 46, 0.92);
      border: 1px solid rgba(245, 196, 81, 0.25);
      border-radius: 20px;
      padding: 24px 20px;
      box-shadow: 0 20px 50px rgba(0, 0, 0, 0.45);
    }}
    .brand {{
      display: flex;
      align-items: center;
      gap: 12px;
      margin-bottom: 18px;
    }}
    .brand img {{
      width: 48px;
      height: 48px;
      border-radius: 12px;
    }}
    .brand h1 {{
      margin: 0;
      font-size: 1.25rem;
      color: #f5c451;
    }}
    .brand p {{
      margin: 2px 0 0;
      font-size: 0.85rem;
      color: #9aa7c7;
    }}
    .field {{ margin-bottom: 14px; }}
    label {{
      display: block;
      font-size: 0.9rem;
      color: #cfd8f3;
      margin-bottom: 6px;
    }}
    .pw-wrap {{
      position: relative;
      display: flex;
      align-items: center;
    }}
    input[type="text"], input[type="password"] {{
      width: 100%;
      padding: 13px 14px;
      border-radius: 12px;
      border: 1px solid rgba(255, 255, 255, 0.14);
      background: #0d1429;
      color: #fff;
      font-size: 16px;
      outline: none;
    }}
    input[type="text"]:focus, input[type="password"]:focus {{
      border-color: #f5c451;
      box-shadow: 0 0 0 3px rgba(245, 196, 81, 0.18);
    }}
    .pw-toggle {{
      position: absolute;
      left: 10px;
      background: transparent;
      border: none;
      color: #9aa7c7;
      font-size: 0.82rem;
      cursor: pointer;
      padding: 6px 8px;
    }}
    .remember {{
      display: flex;
      align-items: center;
      gap: 8px;
      margin: 12px 0 18px;
      font-size: 0.9rem;
      color: #cfd8f3;
      cursor: pointer;
    }}
    .remember input {{ width: 18px; height: 18px; accent-color: #f5c451; }}
    .submit-btn {{
      width: 100%;
      padding: 14px;
      border: none;
      border-radius: 12px;
      background: linear-gradient(135deg, #f5c451, #d99b26);
      color: #0b1020;
      font-size: 1rem;
      font-weight: 700;
      cursor: pointer;
    }}
    .err {{
      background: rgba(239, 68, 68, 0.16);
      border: 1px solid rgba(239, 68, 68, 0.45);
      color: #fecaca;
      border-radius: 10px;
      padding: 10px 12px;
      font-size: 0.88rem;
      margin-bottom: 14px;
    }}
    .note {{
      margin-top: 14px;
      text-align: center;
      font-size: 0.8rem;
      color: #8896b8;
    }}
  </style>
</head>
<body>
  <main class="card">
    <div class="brand">
      <img src="/icon-192.png" alt="GoldBot MT5">
      <div>
        <h1>GoldBot MT5</h1>
        <p>لوحة التحكم الحية وإشعارات الصفقات</p>
      </div>
    </div>
    {err_block}
    <form method="post" action="/login">
      <input type="hidden" name="next" value="{html.escape(safe_next, quote=True)}">
      <div class="field">
        <label for="username">اسم المستخدم</label>
        <input
          type="text"
          id="username"
          name="username"
          autocomplete="username"
          autocapitalize="none"
          autocorrect="off"
          spellcheck="false"
          enterkeyhint="next"
          required
        >
      </div>
      <div class="field">
        <label for="current-password">كلمة المرور</label>
        <div class="pw-wrap">
          <input
            type="password"
            id="current-password"
            name="password"
            autocomplete="current-password"
            enterkeyhint="done"
            required
          >
          <button type="button" class="pw-toggle" id="pwToggle" aria-label="إظهار أو إخفاء كلمة المرور">إظهار</button>
        </div>
      </div>
      <label class="remember" for="remember">
        <input type="checkbox" id="remember" name="remember" value="1" checked>
        <span>حفظ تسجيل الدخول على هذا الجهاز (180 يوم)</span>
      </label>
      <button type="submit" class="submit-btn">تسجيل الدخول</button>
    </form>
    <p class="note">بمجرد تسجيل الدخول، سيبقى التطبيق مفتوحاً تلقائياً على جهازك.</p>
  </main>
  <script>
    const pwInput = document.getElementById("current-password");
    const pwBtn = document.getElementById("pwToggle");
    if (pwInput && pwBtn) {{
      pwBtn.addEventListener("click", () => {{
        const show = pwInput.type === "password";
        pwInput.type = show ? "text" : "password";
        pwBtn.textContent = show ? "إخفاء" : "إظهار";
      }});
    }}
  </script>
</body>
</html>
"""
    return page.encode("utf-8")


class ControlPanelHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args) -> None:  # noqa: A002
        return

    def _is_https_request(self) -> bool:
        proto = self.headers.get("X-Forwarded-Proto", "").split(",")[0].strip().lower()
        return proto == "https"

    def _session_cookie_header(self, token: str, max_age: int) -> str:
        exp_dt = datetime.fromtimestamp(time.time() + max_age, tz=timezone.utc)
        exp_str = exp_dt.strftime("%a, %d %b %Y %H:%M:%S GMT")
        parts = [
            f"{SESSION_COOKIE_NAME}={token}",
            "Path=/",
            f"Max-Age={max_age}",
            f"Expires={exp_str}",
            "HttpOnly",
            "SameSite=Lax",
        ]
        if self._is_https_request():
            parts.append("Secure")
        return "; ".join(parts)

    def _is_authorized(self) -> bool:
        expected_user, expected_pw = get_credentials()
        if not expected_pw:
            return False

        # 1. Persistent signed HttpOnly session cookie (ideal for iOS standalone PWA)
        cookie_hdr = self.headers.get("Cookie", "")
        if cookie_hdr:
            try:
                jar = http.cookies.SimpleCookie()
                jar.load(cookie_hdr)
                morsel = jar.get(SESSION_COOKIE_NAME)
                if morsel and _verify_session_token(morsel.value, expected_user, expected_pw):
                    return True
            except Exception:
                pass

        # 2. HTTP Basic Auth fallback (for curl / API clients)
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Basic "):
            return False
        try:
            decoded = base64.b64decode(auth[6:].strip()).decode("utf-8")
            user, pw = decoded.split(":", 1)
        except Exception:
            return False
        return hmac.compare_digest(user, expected_user) and hmac.compare_digest(pw, expected_pw)

    def _require_auth(self, path: str = "") -> None:
        if path.startswith("/api/") or path.startswith("/data/"):
            self._send_json(401, {"ok": False, "error": "Authentication required"})
            return
        next_target = self.path if (self.path.startswith("/") and not self.path.startswith("//")) else "/?tab=live"
        loc = "/login"
        if next_target not in ("/", "/login", "/logout"):
            loc = f"/login?next={urllib.parse.quote(next_target, safe='/?=&')}"
        self.send_response(302)
        self.send_header("Location", loc)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _send_json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_bytes(self, code: int, body: bytes, content_type: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path

        if path in PUBLIC_PWA_PATHS:
            target = (DASHBOARD_DIR / path.lstrip("/")).resolve()
            if str(target).startswith(str(DASHBOARD_DIR.resolve())) and target.is_file():
                ctype, _ = mimetypes.guess_type(str(target))
                if not ctype:
                    ctype = "application/octet-stream"
                if ctype.startswith("text/") or ctype in ("application/javascript", "application/json"):
                    ctype = f"{ctype}; charset=utf-8"
                body = target.read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", ctype)
                self.send_header("Cache-Control", "no-cache")
                if path == "/sw.js":
                    self.send_header("Service-Worker-Allowed", "/")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

        if path == "/login":
            qs = urllib.parse.parse_qs(parsed.query)
            next_url = (qs.get("next") or ["/?tab=live"])[0]
            if self._is_authorized():
                safe_next = next_url if (next_url.startswith("/") and not next_url.startswith("//")) else "/?tab=live"
                self.send_response(302)
                self.send_header("Location", safe_next)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self._send_bytes(200, _render_login_html("", next_url), "text/html; charset=utf-8")
            return

        if path == "/logout":
            self.send_response(302)
            self.send_header("Set-Cookie", self._session_cookie_header("", 0))
            self.send_header("Location", "/login")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if not self._is_authorized():
            self._require_auth(path)
            return

        if path == "/api/health":
            self._send_json(
                200,
                {
                    "panel": True,
                    "container_status": get_container_status(),
                    "vnc_port": 3000,
                    "webpush_available": WEBPUSH_AVAILABLE,
                    "updated_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
                },
            )
            return

        if path == "/api/push/public-key":
            vapid = load_vapid_keys()
            subs = load_push_subs()
            self._send_json(
                200,
                {
                    "ok": bool(vapid),
                    "available": WEBPUSH_AVAILABLE,
                    "public_key": vapid["public_key"] if vapid else "",
                    "subscribers_count": len(subs),
                },
            )
            return

        if path == "/api/alerts":
            cfg = load_alerts_config()
            with ALERTS_LOCK:
                alerts_copy = list(RECENT_ALERTS)
            self._send_json(
                200,
                {
                    "enabled": cfg["enabled"],
                    "topic": cfg["topic"],
                    "server": cfg["server"],
                    "recent_alerts": alerts_copy,
                },
            )
            return

        if path == "/api/mt5-logs":
            logs_out = []
            if MT5_CONFIG_DIR.exists():
                found_logs = []
                for dirpath, _dirnames, filenames in os.walk(MT5_CONFIG_DIR):
                    norm_dir = dirpath.replace("\\", "/").lower()
                    if not (norm_dir.endswith("/mql5/logs") or norm_dir.endswith("/metatrader 5/logs")):
                        continue
                    for fname in filenames:
                        if fname.lower().endswith(".log") and fname.lower() != "metaeditor.log":
                            full = os.path.join(dirpath, fname)
                            try:
                                found_logs.append((os.path.getmtime(full), full))
                            except OSError:
                                pass
                for _mtime, full in sorted(found_logs)[-2:]:
                    try:
                        raw = Path(full).read_bytes()
                        txt = raw.decode("utf-16-le", errors="ignore") if b"\x00" in raw[:200] else raw.decode("utf-8", errors="ignore")
                        lines = [ln.lstrip("\ufeff") for ln in txt.splitlines() if ln.strip()][-30:]
                        rel_name = os.path.relpath(full, MT5_CONFIG_DIR)
                        logs_out.append(f"=== {rel_name} ===\n" + "\n".join(lines))
                    except Exception as exc:
                        logs_out.append(f"=== {full} (error: {exc}) ===")
            output = "\n\n".join(logs_out) if logs_out else "لم يتم العثور على ملفات سجل MT5 بعد."
            self._send_json(200, {"ok": True, "output": output})
            return

        if path == "/data/live_status.json":
            snap = read_live_status_snapshot()
            if snap is not None:
                self._send_bytes(200, snap[0], "application/json; charset=utf-8")
                return
            fallback = DASHBOARD_DIR / "data" / "live_status.json"
            if fallback.exists():
                self._send_bytes(200, fallback.read_bytes(), "application/json; charset=utf-8")
                return
            self._send_json(200, {"connected": False, "open_positions": []})
            return

        if path == "/data/results.json":
            csv_file = find_first("**/Common/Files/GoldBot/trades_log.csv")
            if csv_file and os.path.exists(csv_file):
                try:
                    from engine.mt5_report_importer import import_mt5_trades_csv

                    init_bal = 10000.0
                    sym = "XAUUSD"
                    tf = "M15"
                    live_file = find_first("**/Common/Files/GoldBot/live_status.json")
                    if live_file and os.path.exists(live_file):
                        try:
                            ld = json.loads(Path(live_file).read_text(encoding="utf-8", errors="ignore"))
                            sym = str(ld.get("symbol") or sym)
                            raw_tf = str(ld.get("timeframe") or tf).replace("PERIOD_", "")
                            if raw_tf:
                                tf = raw_tf
                            cur_bal = float(ld.get("balance") or 0.0)
                            if cur_bal > 0.0:
                                total_pnl = 0.0
                                with open(csv_file, "r", encoding="utf-8-sig", errors="ignore", newline="") as cf:
                                    for r in csv.DictReader(cf):
                                        try:
                                            total_pnl += float(r.get("pnl") or 0.0)
                                        except Exception:
                                            pass
                                est_init = round(cur_bal - total_pnl, 2)
                                init_bal = est_init if est_init > 0.0 else cur_bal
                        except Exception:
                            pass

                    report = import_mt5_trades_csv(csv_file, initial_balance=init_bal, symbol=sym, timeframe=tf)
                    if report.get("strategies"):
                        self._send_json(200, report)
                        return
                except Exception:
                    pass
            fallback = DASHBOARD_DIR / "data" / "results.json"
            if fallback.exists():
                self._send_bytes(200, fallback.read_bytes(), "application/json; charset=utf-8")
                return
            self._send_json(404, {"error": "results.json not found"})
            return

        # Serve static dashboard files safely
        rel = "index.html" if path in ("/", "") else path.lstrip("/")
        target = (DASHBOARD_DIR / rel).resolve()
        if not str(target).startswith(str(DASHBOARD_DIR.resolve())) or not target.is_file():
            self._send_bytes(404, b"Not Found", "text/plain; charset=utf-8")
            return

        ctype, _ = mimetypes.guess_type(str(target))
        if not ctype:
            ctype = "application/octet-stream"
        if ctype.startswith("text/") or ctype in ("application/javascript", "application/json"):
            ctype = f"{ctype}; charset=utf-8"
        self._send_bytes(200, target.read_bytes(), ctype)

    def do_POST(self) -> None:
        path = self.path.split("?", 1)[0]

        if path == "/login":
            expected_user, expected_pw = get_credentials()
            try:
                content_len = int(self.headers.get("Content-Length", "0"))
                raw_body = self.rfile.read(min(content_len, 4096)).decode("utf-8", errors="ignore")
                ctype = (self.headers.get("Content-Type") or "").lower()
                if "application/json" in ctype:
                    data = json.loads(raw_body)
                    user = str(data.get("username") or "").strip()
                    pw = str(data.get("password") or "")
                    remember = bool(data.get("remember", True))
                    next_url = str(data.get("next") or "/?tab=live")
                else:
                    form = urllib.parse.parse_qs(raw_body, keep_blank_values=True)
                    user = (form.get("username") or [""])[0].strip()
                    pw = (form.get("password") or [""])[0]
                    remember = bool(form.get("remember"))
                    next_url = (form.get("next") or ["/?tab=live"])[0]
            except Exception:
                user, pw, remember, next_url = "", "", True, "/?tab=live"

            safe_next = next_url if (next_url.startswith("/") and not next_url.startswith("//")) else "/?tab=live"
            if expected_pw and hmac.compare_digest(user, expected_user) and hmac.compare_digest(pw, expected_pw):
                ttl = SESSION_MAX_AGE if remember else 24 * 3600
                token = _make_session_token(expected_user, expected_pw, ttl_seconds=ttl)
                self.send_response(303)
                self.send_header("Set-Cookie", self._session_cookie_header(token, ttl))
                self.send_header("Location", safe_next)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            self._send_bytes(
                401,
                _render_login_html("اسم المستخدم أو كلمة المرور غير صحيحة. حاول مرة أخرى.", safe_next),
                "text/html; charset=utf-8",
            )
            return

        if not self._is_authorized():
            self._require_auth(path)
            return

        if path == "/api/deploy-ea":
            ok, output = run_shell(["bash", str(SCRIPT_DIR / "deploy_ea_linux.sh")], timeout=180)
            if ok and (MT5_CONFIG_DIR / "goldbot_attach.ini").exists():
                r_ok, r_out = _relaunch_mt5_with_ini("goldbot_attach.ini")
                if r_ok:
                    output += "\n\n✅ تمت إعادة تحميل MT5 بالنسخة الجديدة من GoldBot_EA تلقائياً."
                else:
                    output += f"\n\n⚠️ تم التحديث والترجمة، لكن تعذر إعادة تشغيل MT5 تلقائياً: {r_out}"
            self._send_json(200 if ok else 500, {"ok": ok, "output": output})
            return

        if path == "/api/restart-mt5":
            ok, output = run_shell(["docker", "restart", "goldbot-mt5"], timeout=60)
            self._send_json(200 if ok else 500, {"ok": ok, "output": output})
            return

        if path == "/api/push/subscribe":
            try:
                content_len = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(min(content_len, 8192)).decode("utf-8"))
                count = save_push_sub(payload)
            except Exception as exc:
                self._send_json(400, {"ok": False, "error": f"بيانات الاشتراك غير صالحة: {exc}"})
                return
            self._send_json(
                200,
                {
                    "ok": True,
                    "subscribers_count": count,
                    "output": f"✅ تم تفعيل إشعارات الآيفون/المتصفح بنجاح! (إجمالي الأجهزة المشتركة: {count})",
                },
            )
            return

        if path == "/api/push/unsubscribe":
            try:
                content_len = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(min(content_len, 4096)).decode("utf-8"))
                ep = str(payload.get("endpoint") or "").strip()
                count = remove_push_sub(ep)
            except Exception as exc:
                self._send_json(400, {"ok": False, "error": str(exc)})
                return
            self._send_json(
                200,
                {
                    "ok": True,
                    "subscribers_count": count,
                    "output": f"تم إلغاء اشتراك هذا الجهاز. (الأجهزة المتبقية: {count})",
                },
            )
            return

        if path == "/api/push/test":
            msg = (
                "🚀 إشعار تجريبي مباشر من تطبيق GoldBot MT5!\n"
                "إشعارات Apple Web Push شغّالة 100% — سيصلك إشعار فوري عند فتح وإغلاق كل صفقة."
            )
            record_alert("info", "إشعار Web Push تجريبي", msg)
            ok, info = send_webpush("🔔 GoldBot MT5: اختبار الإشعارات", msg, tag="goldbot-test")
            self._send_json(200 if ok else 500, {"ok": ok, "output": info})
            return

        if path == "/api/alerts":
            try:
                content_len = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(min(content_len, 2048)).decode("utf-8"))
            except Exception:
                self._send_json(400, {"ok": False, "error": "Invalid JSON"})
                return
            cfg = save_alerts_config(
                enabled=bool(payload.get("enabled", True)),
                topic=str(payload.get("topic", "")),
            )
            self._send_json(200, {"ok": True, "config": cfg, "output": f"تم حفظ إعدادات التنبيهات. القناة: {cfg['topic']}"})
            return

        if path == "/api/alerts/test":
            cfg = load_alerts_config()
            msg = (
                "🔔 تنبيه تجريبي من GoldBot MT5!\n"
                "نظام إشعارات الموبايل (iPhone & Android) يعمل بنجاح.\n"
                "سيصلك إشعار فوري عند فتح وإغلاق كل صفقة."
            )
            record_alert("info", "تنبيه تجريبي", msg)
            ok, info = send_ntfy("GoldBot MT5: Test Alert", msg, priority="high", tags="white_check_mark")
            self._send_json(200 if ok else 500, {"ok": ok, "topic": cfg["topic"], "output": info})
            return

        if path == "/api/change-timeframe":
            try:
                content_len = int(self.headers.get("Content-Length", "0"))
                if content_len <= 0 or content_len > 2048:
                    self._send_json(400, {"ok": False, "error": "Invalid request body size"})
                    return
                payload = json.loads(self.rfile.read(content_len).decode("utf-8"))
            except Exception:
                self._send_json(400, {"ok": False, "error": "Invalid JSON payload"})
                return

            symbol = str(payload.get("symbol", "XAUUSD")).strip().upper() or "XAUUSD"
            raw_tf = str(payload.get("timeframe", "M1,M5,M15")).strip().upper().replace("+", ",") or "M1,M5,M15"
            valid_tfs = ("M1", "M5", "M15", "M30", "H1", "H4", "D1")
            tf_parts = [p.strip() for p in raw_tf.split(",") if p.strip()]
            if not tf_parts or any(p not in valid_tfs for p in tf_parts):
                self._send_json(400, {"ok": False, "error": "فريم غير صالح."})
                return
            # Deduplicate preserving order (max 4 parallel slots)
            tf_list: list[str] = []
            for p in tf_parts:
                if p not in tf_list and len(tf_list) < 4:
                    tf_list.append(p)
            is_multi_tf = len(tf_list) > 1
            chart_tf = tf_list[0]
            tfs_spec = ",".join(tf_list) if is_multi_tf else ""
            tf_display = "+".join(tf_list)

            try:
                strategy_mode = int(payload.get("strategy_mode", 0))
            except Exception:
                strategy_mode = 0
            if strategy_mode not in (0, 1, 2):
                strategy_mode = 0

            default_risk = 0.5 if (is_multi_tf or chart_tf in ("M1", "M5")) else 1.0
            try:
                risk_pct = float(payload.get("risk_pct", default_risk))
            except Exception:
                risk_pct = default_risk
            risk_pct = max(0.1, min(5.0, risk_pct))

            try:
                max_loss_pct = float(payload.get("max_loss_pct", 50.0))
            except Exception:
                max_loss_pct = 50.0
            max_loss_pct = max(1.0, min(100.0, max_loss_pct))

            strat_names = {0: "Session Breakout", 1: "Trend Pullback", 2: "Mean Reversion"}
            preset_name = "goldbot_params.set"
            presets_dir = MT5_CONFIG_DIR / ".wine" / "drive_c" / "Program Files" / "MetaTrader 5" / "MQL5" / "Presets"
            presets_dir.mkdir(parents=True, exist_ok=True)
            preset_path = presets_dir / preset_name
            preset_content = (
                f"InpStrategyMode={strategy_mode}\n"
                f"InpMultiTimeframes={tfs_spec}\n"
                f"InpRiskPerTradePct={risk_pct:.2f}\n"
                f"InpDailyLossLimitPct={max_loss_pct:.2f}\n"
                f"InpMaxDrawdownPct={max_loss_pct:.2f}\n"
                "InpBlockExtremeVol=true\n"
                "InpMaxSpreadPoints=100\n"
            )
            preset_path.write_text(preset_content, encoding="utf-8")
            try:
                os.chown(preset_path, 911, 911)
            except Exception:
                pass
            os.chmod(preset_path, 0o644)

            common_block = ""
            startup_ini = MT5_CONFIG_DIR / "goldbot_startup.ini"
            if startup_ini.exists():
                in_common = False
                kept: list[str] = []
                for ln in startup_ini.read_text(encoding="utf-8", errors="ignore").splitlines():
                    stripped = ln.strip()
                    if stripped.startswith("["):
                        in_common = stripped.lower() == "[common]"
                    if in_common:
                        kept.append(ln)
                if kept:
                    common_block = "\n".join(kept).rstrip() + "\n\n"

            ini_content = (
                f"{common_block}"
                "[Experts]\n"
                "AllowLiveTrading=1\n"
                "AllowDllImport=0\n"
                "Enabled=1\n"
                "\n"
                "[StartUp]\n"
                "Expert=GoldBot\\GoldBot_EA\n"
                f"ExpertParameters={preset_name}\n"
                f"Symbol={symbol}\n"
                f"Period={chart_tf}\n"
            )
            MT5_CONFIG_DIR.mkdir(parents=True, exist_ok=True)
            ini_path = MT5_CONFIG_DIR / "goldbot_attach.ini"
            ini_path.write_text(ini_content, encoding="utf-8")
            try:
                os.chown(ini_path, 911, 911)
            except Exception:
                pass
            os.chmod(ini_path, 0o600)

            # Instant 5-second hot-switch when GoldBot_EA v2.30+ is already running
            live_file = find_first("**/Common/Files/GoldBot/live_status.json")
            hot_switched = False
            if live_file and os.path.exists(live_file):
                try:
                    age_sec = time.time() - os.path.getmtime(live_file)
                    ld = json.loads(Path(live_file).read_text(encoding="utf-8", errors="ignore"))
                    ea_ver = str(ld.get("ea_version", ""))
                    ver_parts = tuple(int(x) for x in ea_ver.split(".") if x.isdigit())
                    if age_sec <= 90 and len(ver_parts) >= 2 and ver_parts >= (2, 30):
                        goldbot_dir = Path(live_file).parent
                        override_path = goldbot_dir / "runtime_override.txt"
                        override_path.write_text(
                            f"strategy_mode={strategy_mode}\nrisk_pct={risk_pct:.2f}\ndaily_loss_limit_pct={max_loss_pct:.2f}\nmax_drawdown_pct={max_loss_pct:.2f}\ntimeframes={tfs_spec}\n",
                            encoding="utf-8",
                        )
                        cmd_path = goldbot_dir / "live_command.txt"
                        cmd_path.write_text(
                            f"symbol={symbol}\ntimeframe={chart_tf}\ntimeframes={tfs_spec}\nstrategy_mode={strategy_mode}\nrisk_pct={risk_pct:.2f}\ndaily_loss_limit_pct={max_loss_pct:.2f}\nmax_drawdown_pct={max_loss_pct:.2f}\n",
                            encoding="utf-8",
                        )
                        for p in (override_path, cmd_path):
                            try:
                                os.chown(p, 911, 911)
                            except Exception:
                                pass
                            try:
                                os.chmod(p, 0o666)
                            except Exception:
                                pass
                        hot_switched = True
                except Exception:
                    hot_switched = False

            if hot_switched:
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "instant": True,
                        "output": f"⚡ تم التبديل الفوري إلى {symbol} {tf_display} — استراتيجية {strat_names[strategy_mode]} (مخاطرة {risk_pct:.1f}% | حد خسارة {max_loss_pct:.0f}%). يُطبّق خلال 5 ثواني بدون إعادة تشغيل MT5!",
                    },
                )
                return

            ok, out = _relaunch_mt5_with_ini("goldbot_attach.ini")
            if ok:
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "instant": False,
                        "output": f"تم التحويل إلى {symbol} {tf_display} — استراتيجية {strat_names[strategy_mode]} (مخاطرة {risk_pct:.1f}% | حد خسارة {max_loss_pct:.0f}%). انتظر إقلاع MT5 لتحديث الحالة الحية.",
                    },
                )
            else:
                self._send_json(500, {"ok": False, "output": f"تعذر إعادة تشغيل MT5 على الفريم الجديد: {out}"})
            return

        if path == "/api/connect-account":
            try:
                content_len = int(self.headers.get("Content-Length", "0"))
                if content_len <= 0 or content_len > 4096:
                    self._send_json(400, {"ok": False, "error": "Invalid request body size"})
                    return
                payload = json.loads(self.rfile.read(content_len).decode("utf-8"))
            except Exception:
                self._send_json(400, {"ok": False, "error": "Invalid JSON payload"})
                return

            login = str(payload.get("login", "")).strip()
            password = str(payload.get("password", ""))
            server = str(payload.get("server", "")).strip()
            symbol = str(payload.get("symbol", "XAUUSD")).strip().upper() or "XAUUSD"
            timeframe = str(payload.get("timeframe", "H1")).strip().upper() or "H1"

            if not login.isdigit():
                self._send_json(400, {"ok": False, "error": "رقم الحساب (Login) يجب أن يكون أرقاماً فقط."})
                return
            if not password:
                self._send_json(400, {"ok": False, "error": "يرجى إدخال كلمة مرور حساب MT5."})
                return
            if not server:
                self._send_json(400, {"ok": False, "error": "يرجى إدخال اسم السيرفر (مثال: MetaQuotes-Demo)."})
                return
            if timeframe not in ("M1", "M5", "M15", "M30", "H1", "H4", "D1"):
                timeframe = "H1"

            presets_file = MT5_CONFIG_DIR / ".wine" / "drive_c" / "Program Files" / "MetaTrader 5" / "MQL5" / "Presets" / "goldbot_params.set"
            preset_line = "ExpertParameters=goldbot_params.set\n" if presets_file.exists() else ""

            ini_content = (
                "[Common]\n"
                f"Login={login}\n"
                f"Password={password}\n"
                f"Server={server}\n"
                "AutoConfiguration=1\n"
                "\n"
                "[Experts]\n"
                "AllowLiveTrading=1\n"
                "AllowDllImport=0\n"
                "Enabled=1\n"
                "\n"
                "[StartUp]\n"
                "Expert=GoldBot\\GoldBot_EA\n"
                f"{preset_line}"
                f"Symbol={symbol}\n"
                f"Period={timeframe}\n"
            )
            MT5_CONFIG_DIR.mkdir(parents=True, exist_ok=True)
            ini_path = MT5_CONFIG_DIR / "goldbot_startup.ini"
            ini_path.write_text(ini_content, encoding="utf-8")
            try:
                os.chown(ini_path, 911, 911)
            except Exception:
                pass
            os.chmod(ini_path, 0o600)

            term_check = subprocess.run(
                ["docker", "exec", "goldbot-mt5", "bash", "-lc", 'find /config -iname "terminal64.exe" 2>/dev/null | head -n 1'],
                capture_output=True,
                text=True,
                timeout=15,
            )
            term_path = term_check.stdout.strip()
            if term_path:
                ok, out = _relaunch_mt5_with_ini("goldbot_startup.ini")
                if ok:
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "output": f"تم حفظ إعدادات الحساب {login} على {server} وتشغيل MT5 مع GoldBot_EA ({symbol} {timeframe}). انتظر 15 ثانية لتحديث الحالة الحية.",
                        },
                    )
                else:
                    self._send_json(500, {"ok": False, "output": f"تم حفظ الإعدادات لكن تعذر تشغيل MT5 تلقائياً: {out}"})
            else:
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "output": f"تم حفظ إعدادات الحساب {login} على {server} بأمان ({ini_path.name}). افتح شاشة MT5 لأول مرة لإكمال التثبيت التلقائي ثم أعد الضغط.",
                    },
                )
            return

        self._send_json(404, {"ok": False, "error": "Unknown endpoint"})


def main() -> None:
    host = os.environ.get("PANEL_HOST", "0.0.0.0")
    port = int(os.environ.get("PANEL_PORT", "8080"))
    user, pw = get_credentials()
    if not pw:
        print(f"[ERROR] No password found in {ENV_FILE} (VNC_PASSWORD). Run setup_linux_vps.sh first.", file=sys.stderr)
        sys.exit(1)
    load_alerts_config()
    watcher = threading.Thread(target=_trade_alert_watcher, daemon=True)
    watcher.start()
    watchdog = threading.Thread(target=_mt5_auto_recovery_watchdog, daemon=True)
    watchdog.start()
    print(f"GoldBot Private Control Panel listening on http://{host}:{port} (user: {user})")
    server = ThreadingHTTPServer((host, port), ControlPanelHandler)
    server.serve_forever()


if __name__ == "__main__":
    main()
