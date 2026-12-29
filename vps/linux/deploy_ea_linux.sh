#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MT5_CONFIG="${SCRIPT_DIR}/mt5_config"
NO_PULL=0

if [ "${1:-}" = "--no-pull" ]; then
  NO_PULL=1
fi

if [ "${NO_PULL}" -eq 0 ]; then
  if [ -d "${REPO_ROOT}/.git" ] && command -v git >/dev/null 2>&1; then
    echo "Updating repo via git pull..."
    (cd "${REPO_ROOT}" && git pull --ff-only) || echo "[WARN] git pull skipped."
  else
    echo "Downloading latest goldbot-mt5 archive from GitHub..."
    TMP_DIR="$(mktemp -d)"
    curl -fsSL "https://github.com/hasanakra/goldbot-mt5/archive/refs/heads/main.zip" -o "${TMP_DIR}/goldbot.zip"
    if command -v unzip >/dev/null 2>&1; then
      unzip -qo "${TMP_DIR}/goldbot.zip" -d "${TMP_DIR}"
      cp -rf "${TMP_DIR}/goldbot-mt5-main/mql5/MQL5/." "${REPO_ROOT}/mql5/MQL5/"
    else
      echo "[WARN] unzip not installed; using existing local mql5/MQL5 files."
    fi
    rm -rf "${TMP_DIR}"
  fi
fi

# Locate MT5 MQL5 folder inside persistent volume
MQL5_DIR=""
if [ -d "${MT5_CONFIG}" ]; then
  FOUND_TERMINAL="$(find "${MT5_CONFIG}" -type d -path "*MetaQuotes/Terminal/*/MQL5" 2>/dev/null | head -n 1 || true)"
  if [ -n "${FOUND_TERMINAL}" ]; then
    MQL5_DIR="${FOUND_TERMINAL}"
  else
    FOUND_PROG="$(find "${MT5_CONFIG}" -type d -path "*MetaTrader 5/MQL5" 2>/dev/null | head -n 1 || true)"
    if [ -n "${FOUND_PROG}" ]; then
      MQL5_DIR="${FOUND_PROG}"
    fi
  fi
fi

if [ -z "${MQL5_DIR}" ]; then
  echo "[INFO] MT5 MQL5 directory not found yet under ${MT5_CONFIG}."
  echo "       Open http://localhost:3000, let MT5 complete its first launch, then re-run this script."
  exit 1
fi

echo "Found MT5 MQL5 folder: ${MQL5_DIR}"
mkdir -p "${MQL5_DIR}/Include/GoldBot" "${MQL5_DIR}/Experts/GoldBot"
cp -f "${REPO_ROOT}/mql5/MQL5/Include/GoldBot/"* "${MQL5_DIR}/Include/GoldBot/"
cp -f "${REPO_ROOT}/mql5/MQL5/Experts/GoldBot/"* "${MQL5_DIR}/Experts/GoldBot/"
echo "Copied GoldBot_EA.mq5 and Include modules successfully."

# Attempt automatic compilation via Wine inside the container
METAEDITOR_IN_CONTAINER="$(docker exec goldbot-mt5 bash -lc 'find /config -iname "metaeditor64.exe" 2>/dev/null | head -n 1' 2>/dev/null || true)"
if [ -n "${METAEDITOR_IN_CONTAINER}" ]; then
  EA_REL="${MQL5_DIR#${MT5_CONFIG}}"
  EA_CONTAINER="/config${EA_REL}/Experts/GoldBot/GoldBot_EA.mq5"
  echo "Compiling GoldBot_EA.mq5 inside container..."
  docker exec goldbot-mt5 bash -lc "wine '${METAEDITOR_IN_CONTAINER}' /compile:'${EA_CONTAINER}' /log:'/config/goldbot_compile.log'" || true
  if [ -f "${MT5_CONFIG}/goldbot_compile.log" ]; then
    echo "--- Compile Log (last 15 lines) ---"
    tail -n 15 "${MT5_CONFIG}/goldbot_compile.log" || true
  fi
else
  echo "[INFO] metaeditor64.exe not located yet. Open MetaEditor inside MT5 (F4) and press F7 on GoldBot_EA.mq5."
fi
