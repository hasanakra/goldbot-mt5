#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"

echo "=== GoldBot MT5 Linux VPS Setup (Docker + Wine + noVNC) ==="

# 1. Check RAM & Swap
TOTAL_RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
TOTAL_SWAP_MB=$(free -m | awk '/^Swap:/{print $2}')
COMBINED_MB=$((TOTAL_RAM_MB + TOTAL_SWAP_MB))
echo "Detected RAM: ${TOTAL_RAM_MB} MB | Swap: ${TOTAL_SWAP_MB} MB (Total: ${COMBINED_MB} MB)"

if [ "${COMBINED_MB}" -lt 3000 ]; then
  if [ "$(id -u)" -eq 0 ] && [ ! -f /swapfile ]; then
    echo "Low memory detected (<3GB total). Creating 2GB swapfile for MT5 + Wine stability..."
    fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo "/swapfile none swap sw 0 0" >> /etc/fstab
    echo "2GB swapfile enabled."
  else
    echo "[WARN] Total RAM+Swap is below 3000 MB. Recommended: run as root to auto-create a 2GB swapfile."
  fi
fi

# 2. Install Docker + Compose plugin if missing
if ! command -v docker >/dev/null 2>&1; then
  echo "Installing Docker..."
  if [ "$(id -u)" -eq 0 ]; then
    apt-get update -y
    apt-get install -y ca-certificates curl gnupg openssl
    curl -fsSL https://get.docker.com | sh
  else
    sudo apt-get update -y
    sudo apt-get install -y ca-certificates curl gnupg openssl
    curl -fsSL https://get.docker.com | sudo sh
  fi
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Installing docker-compose-plugin..."
  if [ "$(id -u)" -eq 0 ]; then
    apt-get update -y && apt-get install -y docker-compose-plugin
  else
    sudo apt-get update -y && sudo apt-get install -y docker-compose-plugin
  fi
fi

# 3. Create .env with strong auto-generated password if missing
if [ ! -f "${ENV_FILE}" ]; then
  GEN_PASS="$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16)"
  BIND_ADDR="${VNC_BIND:-127.0.0.1}"
  cat > "${ENV_FILE}" <<EOF
VNC_USER=goldbot
VNC_PASSWORD=${GEN_PASS}
VNC_BIND=${BIND_ADDR}
EOF
  chmod 600 "${ENV_FILE}"
  echo "Created ${ENV_FILE} with auto-generated credentials."
fi

# shellcheck disable=SC1090
source "${ENV_FILE}"

# 4. Prepare persistent directory & start container
mkdir -p "${SCRIPT_DIR}/mt5_config"
echo "Starting goldbot-mt5 container..."
(cd "${SCRIPT_DIR}" && docker compose up -d)

echo "Waiting 8 seconds for container initialization..."
sleep 8

# 5. Copy GoldBot EA files if MT5 MQL5 directory is already initialized
if [ -f "${SCRIPT_DIR}/deploy_ea_linux.sh" ]; then
  bash "${SCRIPT_DIR}/deploy_ea_linux.sh" --no-pull || echo "[INFO] Open MT5 once via browser to finish initial wizard, then re-run: bash vps/linux/deploy_ea_linux.sh"
fi

echo ""
echo "=================================================================="
echo "GoldBot MT5 Container is RUNNING 24/7!"
echo "------------------------------------------------------------------"
echo "1) Open an SSH tunnel from your computer:"
echo "   ssh -L 3000:localhost:3000 root@YOUR_VPS_IP"
echo "2) Open in your browser:"
echo "   http://localhost:3000"
echo "3) Login credentials:"
echo "   User:     ${VNC_USER:-goldbot}"
echo "   Password: ${VNC_PASSWORD}"
echo "------------------------------------------------------------------"
echo "Saved credentials file: ${ENV_FILE}"
echo "After MT5 finishes first-time setup, run:"
echo "   bash ${REPO_ROOT}/vps/linux/deploy_ea_linux.sh"
echo "=================================================================="
