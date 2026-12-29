#!/usr/bin/env python3
"""Private password-protected Live Control Panel for GoldBot MT5 on Linux VPS."""

from __future__ import annotations

import base64
import glob
import hmac
import json
import mimetypes
import os
import subprocess
import sys
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Dict, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent
DASHBOARD_DIR = REPO_ROOT / "dashboard"
MT5_CONFIG_DIR = SCRIPT_DIR / "mt5_config"
ENV_FILE = SCRIPT_DIR / ".env"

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


def find_first(pattern: str) -> str | None:
    target_suffix = pattern.replace("**/", "").replace("\\", "/")
    if not MT5_CONFIG_DIR.exists():
        return None
    for dirpath, _dirnames, filenames in os.walk(MT5_CONFIG_DIR):
        for fname in filenames:
            full = os.path.join(dirpath, fname)
            if full.replace("\\", "/").endswith(target_suffix):
                return full
    return None


def get_container_status() -> str:
    try:
        res = subprocess.run(
            ["docker", "ps", "-a", "--filter", "name=^goldbot-mt5$", "--format", "{{.Status}}"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        out = res.stdout.strip()
        return out if out else "Not Found"
    except Exception as exc:
        return f"Unknown ({exc})"


def run_shell(cmd: list[str], timeout: int = 120) -> Tuple[bool, str]:
    try:
        res = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True, timeout=timeout)
        output = (res.stdout + "\n" + res.stderr).strip()
        return res.returncode == 0, output[-4000:]
    except Exception as exc:
        return False, str(exc)


def _relaunch_mt5_with_ini(ini_filename: str) -> Tuple[bool, str]:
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


class ControlPanelHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args) -> None:  # noqa: A002
        return

    def _is_authorized(self) -> bool:
        expected_user, expected_pw = get_credentials()
        if not expected_pw:
            return False
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Basic "):
            return False
        try:
            decoded = base64.b64decode(auth[6:].strip()).decode("utf-8")
            user, pw = decoded.split(":", 1)
        except Exception:
            return False
        return hmac.compare_digest(user, expected_user) and hmac.compare_digest(pw, expected_pw)

    def _require_auth(self) -> None:
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="GoldBot MT5 Control Panel"')
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.end_headers()
        self.wfile.write(b"Authentication required")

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
        if not self._is_authorized():
            self._require_auth()
            return

        path = self.path.split("?", 1)[0]

        if path == "/api/health":
            self._send_json(
                200,
                {
                    "panel": True,
                    "container_status": get_container_status(),
                    "vnc_port": 3000,
                    "updated_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
                },
            )
            return

        if path == "/data/live_status.json":
            live_file = find_first("**/Common/Files/GoldBot/live_status.json")
            if live_file and os.path.exists(live_file):
                raw = Path(live_file).read_bytes()
                self._send_bytes(200, raw, "application/json; charset=utf-8")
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

                    report = import_mt5_trades_csv(csv_file, initial_balance=10000.0)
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
        if not self._is_authorized():
            self._require_auth()
            return

        path = self.path.split("?", 1)[0]

        if path == "/api/deploy-ea":
            ok, output = run_shell(["bash", str(SCRIPT_DIR / "deploy_ea_linux.sh")], timeout=180)
            self._send_json(200 if ok else 500, {"ok": ok, "output": output})
            return

        if path == "/api/restart-mt5":
            ok, output = run_shell(["docker", "restart", "goldbot-mt5"], timeout=60)
            self._send_json(200 if ok else 500, {"ok": ok, "output": output})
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
            timeframe = str(payload.get("timeframe", "H1")).strip().upper() or "H1"
            if timeframe not in ("M1", "M5", "M15", "M30", "H1", "H4", "D1"):
                self._send_json(400, {"ok": False, "error": "فريم غير صالح."})
                return

            try:
                strategy_mode = int(payload.get("strategy_mode", 0))
            except Exception:
                strategy_mode = 0
            if strategy_mode not in (0, 1, 2):
                strategy_mode = 0

            default_risk = 0.5 if timeframe in ("M1", "M5") else 1.0
            try:
                risk_pct = float(payload.get("risk_pct", default_risk))
            except Exception:
                risk_pct = default_risk
            risk_pct = max(0.1, min(5.0, risk_pct))

            strat_names = {0: "Session Breakout", 1: "Trend Pullback", 2: "Mean Reversion"}
            preset_name = "goldbot_params.set"
            presets_dir = MT5_CONFIG_DIR / ".wine" / "drive_c" / "Program Files" / "MetaTrader 5" / "MQL5" / "Presets"
            presets_dir.mkdir(parents=True, exist_ok=True)
            preset_path = presets_dir / preset_name
            preset_content = (
                f"InpStrategyMode={strategy_mode}\n"
                f"InpRiskPerTradePct={risk_pct:.2f}\n"
                "InpDailyLossLimitPct=3.00\n"
                "InpBlockExtremeVol=true\n"
                "InpMaxSpreadPoints=100\n"
            )
            preset_path.write_text(preset_content, encoding="utf-8")
            try:
                os.chown(preset_path, 911, 911)
            except Exception:
                pass
            os.chmod(preset_path, 0o644)

            ini_content = (
                "[Experts]\n"
                "AllowLiveTrading=1\n"
                "AllowDllImport=0\n"
                "Enabled=1\n"
                "\n"
                "[StartUp]\n"
                "Expert=GoldBot\\GoldBot_EA\n"
                f"ExpertParameters={preset_name}\n"
                f"Symbol={symbol}\n"
                f"Period={timeframe}\n"
            )
            MT5_CONFIG_DIR.mkdir(parents=True, exist_ok=True)
            ini_path = MT5_CONFIG_DIR / "goldbot_attach.ini"
            ini_path.write_text(ini_content, encoding="utf-8")
            try:
                os.chown(ini_path, 911, 911)
            except Exception:
                pass
            os.chmod(ini_path, 0o644)

            ok, out = _relaunch_mt5_with_ini("goldbot_attach.ini")
            if ok:
                self._send_json(
                    200,
                    {
                        "ok": True,
                        "output": f"تم التحويل إلى {symbol} {timeframe} — استراتيجية {strat_names[strategy_mode]} (مخاطرة {risk_pct:.1f}%). انتظر 20 ثانية لتحديث الحالة الحية.",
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
    print(f"GoldBot Private Control Panel listening on http://{host}:{port} (user: {user})")
    server = ThreadingHTTPServer((host, port), ControlPanelHandler)
    server.serve_forever()


if __name__ == "__main__":
    main()
