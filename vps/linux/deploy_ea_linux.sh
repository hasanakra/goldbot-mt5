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

# Locate MT5 MQL5 folder(s) inside persistent volume
MQL5_DIR=""
if [ -d "${MT5_CONFIG}" ]; then
  FOUND_PROG="$(find "${MT5_CONFIG}" -type d -path "*MetaTrader 5/MQL5" 2>/dev/null | head -n 1 || true)"
  FOUND_TERMINAL="$(find "${MT5_CONFIG}" -type d -path "*MetaQuotes/Terminal/*/MQL5" 2>/dev/null | head -n 1 || true)"
  if [ -n "${FOUND_PROG}" ]; then
    MQL5_DIR="${FOUND_PROG}"
  elif [ -n "${FOUND_TERMINAL}" ]; then
    MQL5_DIR="${FOUND_TERMINAL}"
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
chown -R 911:911 "${MQL5_DIR}/Include/GoldBot" "${MQL5_DIR}/Experts/GoldBot" 2>/dev/null || true

if [ -n "${FOUND_TERMINAL:-}" ] && [ "${FOUND_TERMINAL}" != "${MQL5_DIR}" ]; then
  mkdir -p "${FOUND_TERMINAL}/Include/GoldBot" "${FOUND_TERMINAL}/Experts/GoldBot"
  cp -f "${REPO_ROOT}/mql5/MQL5/Include/GoldBot/"* "${FOUND_TERMINAL}/Include/GoldBot/"
  cp -f "${REPO_ROOT}/mql5/MQL5/Experts/GoldBot/"* "${FOUND_TERMINAL}/Experts/GoldBot/"
  chown -R 911:911 "${FOUND_TERMINAL}/Include/GoldBot" "${FOUND_TERMINAL}/Experts/GoldBot" 2>/dev/null || true
fi
echo "Copied GoldBot_EA.mq5 and Include modules successfully."

# Attempt automatic compilation via Wine inside the container
METAEDITOR_IN_CONTAINER="$(docker exec goldbot-mt5 bash -lc 'find /config -iname "metaeditor64.exe" 2>/dev/null | head -n 1' 2>/dev/null || true)"
if [ -n "${METAEDITOR_IN_CONTAINER}" ]; then
  EA_REL="${MQL5_DIR#${MT5_CONFIG}}"
  EA_CONTAINER="/config${EA_REL}/Experts/GoldBot/GoldBot_EA.mq5"
  if [[ "${EA_CONTAINER}" == *"/drive_c/"* ]]; then
    WIN_REL="${EA_CONTAINER#*/drive_c/}"
    EA_WIN="C:\\${WIN_REL//\//\\}"
  else
    EA_WIN="Z:${EA_CONTAINER//\//\\}"
  fi
  META_DIR="$(dirname "${METAEDITOR_IN_CONTAINER}")"
  EA_LOG="${MQL5_DIR}/Experts/GoldBot/compile.log"
  META_LOG="$(dirname "${MQL5_DIR}")/logs/metaeditor.log"
  echo "Compiling MQL5\\Experts\\GoldBot\\GoldBot_EA.mq5 inside container..."
  rm -f "${EA_LOG}"
  docker exec -u abc -e HOME=/config -e WINEPREFIX=/config/.wine -e DISPLAY=:1 -w "${META_DIR}" goldbot-mt5 \
    wine metaeditor64.exe '/compile:MQL5\Experts\GoldBot\GoldBot_EA.mq5' '/inc:MQL5' '/log:MQL5\Experts\GoldBot\compile.log' 2>&1 || true
  ls -la "${MQL5_DIR}/Experts/GoldBot/" || true
  for LOGF in "${EA_LOG}" "${META_LOG}"; do
    if [ -f "${LOGF}" ]; then
      echo "--- $(basename "${LOGF}") (last 20 lines) ---"
      python3 -c 'import sys; raw=open(sys.argv[1],"rb").read(); txt=raw.decode("utf-16-le","ignore") if b"\x00" in raw[:200] else raw.decode("utf-8","ignore"); print("\n".join([l.lstrip("\ufeff") for l in txt.splitlines() if l.strip()][-20:]))' "${LOGF}" || true
    fi
  done
else
  echo "[INFO] metaeditor64.exe not located yet. Open MetaEditor inside MT5 (F4) and press F7 on GoldBot_EA.mq5."
fi
