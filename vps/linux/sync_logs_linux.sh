#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MT5_CONFIG="${SCRIPT_DIR}/mt5_config"
INITIAL_BALANCE="${1:-10000.0}"
SYMBOL="${2:-XAUUSD}"
TIMEFRAME="${3:-H1}"

OUT_DIR="${REPO_ROOT}/dashboard/data"
mkdir -p "${OUT_DIR}"

# 1. Sync Live Account Info & Open Positions JSON
LIVE_JSON="$(find "${MT5_CONFIG}" -type f -path "*Common/Files/GoldBot/live_status.json" 2>/dev/null | head -n 1 || true)"
if [ -n "${LIVE_JSON}" ]; then
  echo "Found MT5 live status: ${LIVE_JSON}"
  cp -f "${LIVE_JSON}" "${OUT_DIR}/live_status.json"
  {
    printf "window.LIVE_MT5_STATUS = "
    cat "${LIVE_JSON}"
    printf ";\n"
  } > "${OUT_DIR}/live_status.js"
  echo "Updated live_status.json and live_status.js"
else
  echo "[INFO] live_status.json not found yet under ${MT5_CONFIG}. Make sure GoldBot_EA v2.10+ is running."
fi

# 2. Sync Closed Trades CSV (if present)
LOG_CSV="$(find "${MT5_CONFIG}" -type f -path "*Common/Files/GoldBot/trades_log.csv" 2>/dev/null | head -n 1 || true)"
if [ -n "${LOG_CSV}" ]; then
  echo "Found MT5 trade log: ${LOG_CSV}"
  cd "${REPO_ROOT}"
  python3 -m engine.mt5_report_importer \
    --csv "${LOG_CSV}" \
    --balance "${INITIAL_BALANCE}" \
    --symbol "${SYMBOL}" \
    --timeframe "${TIMEFRAME}" \
    --out-dir dashboard/data
  echo "Dashboard closed trades updated from real MT5 Linux VPS logs!"
else
  echo "[INFO] trades_log.csv not found yet (no closed trades recorded yet)."
fi
