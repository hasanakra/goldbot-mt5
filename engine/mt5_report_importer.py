"""Import real MT5 TradeLogger CSV logs into the exact dashboard analytics schema."""

from __future__ import annotations

import argparse
import csv
import json
import os
from collections import defaultdict
from datetime import datetime, timezone
from typing import Any, Dict, List

from .analytics import analyze_strategy_result
from .backtester import DAY_NAMES, classify_session, classify_volatility


def _parse_time(text: str) -> datetime:
    text = text.strip()
    for fmt in ("%Y.%m.%d %H:%M:%S", "%Y.%m.%d %H:%M", "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M"):
        try:
            return datetime.strptime(text, fmt).replace(tzinfo=timezone.utc)
        except ValueError:
            continue
    return datetime.fromisoformat(text.replace("Z", "+00:00")).astimezone(timezone.utc)


def import_mt5_trades_csv(
    csv_path: str,
    initial_balance: float = 10000.0,
    symbol: str = "XAUUSD",
    timeframe: str = "M15",
) -> Dict[str, Any]:
    grouped: Dict[str, List[Dict[str, Any]]] = defaultdict(list)

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        for idx, row in enumerate(reader, start=1):
            strategy_key = (row.get("strategy") or "mt5_live").strip().lower()
            direction = (row.get("direction") or "BUY").strip().upper()
            entry_dt = _parse_time(row["entry_time"])
            exit_dt = _parse_time(row.get("exit_time") or row["entry_time"])
            entry_price = float(row.get("entry_price") or 0.0)
            exit_price = float(row.get("exit_price") or entry_price)
            sl = float(row.get("sl") or 0.0)
            tp = float(row.get("tp") or 0.0)
            lots = float(row.get("lots") or 0.01)
            pnl = float(row.get("pnl") or 0.0)
            exit_reason = (row.get("exit_reason") or "MT5Close").strip()
            atr_ratio = float(row.get("atr_ratio") or 1.0)
            hour_utc = int(row["hour_utc"]) if row.get("hour_utc") not in (None, "") else entry_dt.hour
            session = (row.get("session") or classify_session(hour_utc)).strip()

            # Approximate R multiple from SL distance if available
            sl_dist = abs(entry_price - sl) if sl > 0 else 0.0
            est_risk = sl_dist * lots * 100.0
            r_mult = (pnl / est_risk) if est_risk > 1e-6 else 0.0

            grouped[strategy_key].append(
                {
                    "id": idx,
                    "strategy": strategy_key,
                    "direction": direction,
                    "entry_time": entry_dt.strftime("%Y-%m-%d %H:%M"),
                    "exit_time": exit_dt.strftime("%Y-%m-%d %H:%M"),
                    "entry_price": round(entry_price, 2),
                    "exit_price": round(exit_price, 2),
                    "sl": round(sl, 2),
                    "tp": round(tp, 2),
                    "lots": round(lots, 2),
                    "pnl": round(pnl, 2),
                    "r_multiple": round(r_mult, 2),
                    "exit_reason": exit_reason,
                    "hour_utc": hour_utc,
                    "day_of_week": DAY_NAMES[entry_dt.weekday()],
                    "session": session,
                    "atr_ratio": round(atr_ratio, 2),
                    "volatility_regime": classify_volatility(atr_ratio),
                    "entry_reason": "MT5_Logged",
                }
            )

    base_labels = {
        "trend_pullback": "Trend Pullback",
        "session_breakout": "Session Breakout",
        "mean_reversion": "Mean Reversion",
    }
    tf_suffixes = ("m1", "m5", "m15", "m30", "h1", "h4", "d1")
    strategies_out: List[Dict[str, Any]] = []
    for key, trades in grouped.items():
        trades.sort(key=lambda t: t["exit_time"])
        final_bal = initial_balance + sum(t["pnl"] for t in trades)
        disp_name = key.replace("_", " ").title()
        disp_ar = f"نتائج MT5 الحقيقية ({key})"
        matched_tf = False
        for suf in tf_suffixes:
            if key.endswith(f"_{suf}"):
                base_k = key[: -(len(suf) + 1)]
                base_lbl = base_labels.get(base_k, base_k.replace("_", " ").title())
                disp_name = f"{base_lbl} ({suf.upper()})"
                disp_ar = f"{base_lbl} — فريم {suf.upper()}"
                matched_tf = True
                break
        if not matched_tf and key in base_labels:
            disp_name = base_labels[key]
            disp_ar = f"{base_labels[key]} (السجل السابق)"
        raw = {
            "key": key,
            "name": disp_name,
            "name_ar": disp_ar,
            "description_ar": "بيانات صفقات مستوردة مباشرة من سجل MetaTrader 5.",
            "initial_balance": initial_balance,
            "final_balance": final_bal,
            "trades": trades,
        }
        strategies_out.append(analyze_strategy_result(raw))

    all_times = [t["entry_time"] for s in strategies_out for t in s["trades"]]
    return {
        "meta": {
            "symbol": symbol,
            "timeframe": timeframe,
            "data_source": "mt5_live_log",
            "data_source_label_ar": "سجل صفقات MetaTrader 5 الحقيقي",
            "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
            "bars_count": 0,
            "date_from": min(all_times) if all_times else "-",
            "date_to": max(all_times) if all_times else "-",
            "initial_balance": initial_balance,
            "risk_per_trade_pct": 0.0,
            "daily_loss_limit_pct": 0.0,
            "max_drawdown_pct": 0.0,
            "block_extreme_volatility": False,
        },
        "strategies": strategies_out,
    }


def write_dashboard_outputs(report: Dict[str, Any], out_dir: str) -> None:
    os.makedirs(out_dir, exist_ok=True)
    json_path = os.path.join(out_dir, "results.json")
    js_path = os.path.join(out_dir, "results.js")
    payload = json.dumps(report, ensure_ascii=False, indent=2)
    with open(json_path, "w", encoding="utf-8") as f:
        f.write(payload)
    with open(js_path, "w", encoding="utf-8") as f:
        f.write("window.BACKTEST_RESULTS = ")
        f.write(payload)
        f.write(";\n")


def main() -> None:
    parser = argparse.ArgumentParser(description="Import MT5 TradeLogger CSV into GoldBot dashboard")
    parser.add_argument("--csv", required=True, help="Path to MT5 trades_log.csv")
    parser.add_argument("--balance", type=float, default=10000.0, help="Initial account balance")
    parser.add_argument("--symbol", default="XAUUSD")
    parser.add_argument("--timeframe", default="M15")
    parser.add_argument("--out-dir", default="dashboard/data")
    args = parser.parse_args()

    report = import_mt5_trades_csv(
        csv_path=args.csv,
        initial_balance=args.balance,
        symbol=args.symbol,
        timeframe=args.timeframe,
    )
    write_dashboard_outputs(report, args.out_dir)
    print(f"Imported {len(report['strategies'])} strategy log(s) into {args.out_dir}")


if __name__ == "__main__":
    main()
