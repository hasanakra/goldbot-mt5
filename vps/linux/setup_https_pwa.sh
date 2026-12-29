#!/usr/bin/env bash
set -euo pipefail

# Free HTTPS (sslip.io + Let's Encrypt via Caddy) + Native iOS/Android Web Push (pywebpush)
# Cost: $0 forever — no domain purchase required.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
VENV_DIR="${SCRIPT_DIR}/.venv"
SERVICE_FILE="/etc/systemd/system/goldbot-panel.service"
PANEL_PORT="${PANEL_PORT:-8080}"

CUSTOM_DOMAIN="${1:-}"
if [ -n "${CUSTOM_DOMAIN}" ]; then
  DOMAIN="${CUSTOM_DOMAIN}"
else
  PUBLIC_IP="$(curl -4 -fsSL --max-time 8 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')"
  if [ -z "${PUBLIC_IP}" ]; then
    echo "[ERROR] Could not detect public IPv4 address. Pass domain manually: bash $0 your-domain.sslip.io"
    exit 1
  fi
  DOMAIN="${PUBLIC_IP//./-}.sslip.io"
fi

echo "=== GoldBot MT5 Free HTTPS + Native Apple Web Push Setup ==="
echo "Domain: https://${DOMAIN}"

# 1. Install python3-venv and pywebpush inside isolated venv
if ! "${VENV_DIR}/bin/python3" -c "import pywebpush" >/dev/null 2>&1; then
  echo "Installing Python Web Push library (pywebpush)..."
  apt-get update -y -qq
  apt-get install -y -qq python3-venv python3-pip
  python3 -m venv "${VENV_DIR}"
  "${VENV_DIR}/bin/pip" install --quiet --upgrade pip
  "${VENV_DIR}/bin/pip" install --quiet pywebpush
fi
echo "pywebpush ready."

# 2. Update goldbot-panel.service to run using the venv Python
cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=GoldBot MT5 Private Live Control Panel
After=network.target docker.service

[Service]
Type=simple
WorkingDirectory=${REPO_ROOT}
Environment=PANEL_HOST=0.0.0.0
Environment=PANEL_PORT=${PANEL_PORT}
ExecStart=${VENV_DIR}/bin/python3 ${SCRIPT_DIR}/control_panel.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable goldbot-panel.service
systemctl restart goldbot-panel.service
echo "goldbot-panel.service restarted: $(systemctl is-active goldbot-panel.service)"

# 3. Check if an existing Docker Caddy container already owns port 443
CADDY_CONTAINER="$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | awk '/:443->443/ && tolower($1) ~ /caddy/ {print $1; exit}' || true)"

if [ -n "${CADDY_CONTAINER}" ]; then
  echo "Detected existing Docker Caddy container on port 443: ${CADDY_CONTAINER}"
  systemctl disable --now caddy >/dev/null 2>&1 || true
  UPSTREAM_HOST="${PUBLIC_IP:-169.58.124.4}"
  python3 - "${CADDY_CONTAINER}" "${DOMAIN}" "${UPSTREAM_HOST}" "${PANEL_PORT}" <<'PY'
import json, pathlib, subprocess, sys
container, domain, upstream_host, panel_port = sys.argv[1:5]
mounts = json.loads(subprocess.check_output(["docker", "inspect", container, "--format", "{{json .Mounts}}"]))
cf = None
for m in mounts:
    if m.get("Destination") == "/etc/caddy/Caddyfile":
        cf = pathlib.Path(m["Source"])
    elif m.get("Destination") == "/etc/caddy":
        cf = pathlib.Path(m["Source"]) / "Caddyfile"
if not cf or not cf.exists():
    sys.exit(f"[ERROR] Could not locate mounted Caddyfile for {container}: {mounts}")
txt = cf.read_text(encoding="utf-8", errors="ignore")
if domain not in txt:
    cf.with_suffix(".bak").write_text(txt, encoding="utf-8")
    block = f"\n\n{domain} {{\n    encode gzip\n    reverse_proxy {upstream_host}:{panel_port}\n}}\n"
    cf.write_text(txt.rstrip() + block, encoding="utf-8")
    print(f"Added {domain} -> {upstream_host}:{panel_port} to {cf}")
else:
    print(f"{domain} already configured in {cf}")
subprocess.run(["docker", "exec", container, "caddy", "reload", "--config", "/etc/caddy/Caddyfile"], check=True)
print(f"Reloaded {container} successfully!")
PY
else
  # Install standalone Caddy (free automatic Let's Encrypt HTTPS)
  if ! command -v caddy >/dev/null 2>&1; then
    echo "Installing Caddy web server (free automatic HTTPS)..."
    apt-get update -y -qq
    apt-get install -y -qq debian-keyring debian-archive-keyring apt-transport-https curl gnupg
    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
    apt-get update -y -qq
    apt-get install -y -qq caddy
  fi

  cat > /etc/caddy/Caddyfile <<EOF
${DOMAIN} {
    encode gzip
    reverse_proxy 127.0.0.1:${PANEL_PORT}
}
EOF

  if command -v ufw >/dev/null 2>&1; then
    if ufw status | grep -q "Status: active"; then
      ufw allow 80/tcp >/dev/null || true
      ufw allow 443/tcp >/dev/null || true
      echo "Opened ports 80/tcp and 443/tcp in ufw."
    fi
  fi

  systemctl enable caddy
  systemctl restart caddy
fi

echo "Waiting for Let's Encrypt TLS certificate for https://${DOMAIN} ..."
for i in $(seq 1 20); do
  if curl -fsSL --max-time 6 "https://${DOMAIN}/manifest.json" >/dev/null 2>&1; then
    echo "=================================================================="
    echo "SUCCESS! GoldBot MT5 HTTPS PWA & Apple Web Push is LIVE!"
    echo "Open on iPhone Safari:"
    echo "  https://${DOMAIN}"
    echo ""
    echo "Steps on iPhone (iOS 16.4+):"
    echo "  1) Open https://${DOMAIN} in Safari and sign in."
    echo "  2) Tap Share -> Add to Home Screen."
    echo "  3) Open the GoldBot icon from Home Screen -> Live tab -> Enable Notifications."
    echo "=================================================================="
    exit 0
  fi
  sleep 2
done

echo "[WARN] Certificate may still be issuing. URL: https://${DOMAIN}"
