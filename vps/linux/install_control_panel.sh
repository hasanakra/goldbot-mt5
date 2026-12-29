#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"
SERVICE_FILE="/etc/systemd/system/goldbot-panel.service"
PORT="${PANEL_PORT:-8080}"

if [ ! -f "${ENV_FILE}" ]; then
  echo "[ERROR] ${ENV_FILE} not found. Run setup_linux_vps.sh first."
  exit 1
fi

# shellcheck disable=SC1090
source "${ENV_FILE}"

cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=GoldBot MT5 Private Live Control Panel
After=network.target docker.service

[Service]
Type=simple
WorkingDirectory=${REPO_ROOT}
Environment=PANEL_HOST=0.0.0.0
Environment=PANEL_PORT=${PORT}
ExecStart=/usr/bin/env python3 ${SCRIPT_DIR}/control_panel.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable goldbot-panel.service
systemctl restart goldbot-panel.service

if command -v ufw >/dev/null 2>&1; then
  if ufw status | grep -q "Status: active"; then
    ufw allow "${PORT}/tcp" >/dev/null || true
    echo "Opened port ${PORT}/tcp in ufw."
  fi
fi

VPS_IP="$(hostname -I | awk '{print $1}')"
echo "=================================================================="
echo "GoldBot Private Control Panel is RUNNING 24/7!"
echo "URL:      http://${VPS_IP}:${PORT}"
echo "User:     ${VNC_USER:-goldbot}"
echo "Password: ${VNC_PASSWORD}"
echo "Status:   $(systemctl is-active goldbot-panel.service)"
echo "=================================================================="
