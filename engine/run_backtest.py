"""Main CLI runner for comparing all 3 Gold (XAUUSD) strategies and publishing dashboard data."""

from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime, timezone
from typing import Any, Dict

from .analytics import analyze_strategy_result
from .backtester import run_backtest
from .data_loader import fetch_online_gold, generate_sample_xauusd_m15, load_mt5_csv
from .mt5_report_importer import write_dashboard_outputs
from .strategies import IndicatorCache, build_strategies


DATA_SOURCE_LABELS_AR = {
    "mt5_csv": "بيانات تاريخية حقيقية من MT5 CSV",
    "yfinance_gc_f": "بيانات سوق الذهب الحية (Yahoo Finance GC=F)",
    "synthetic_sample": "بيانات اختبارية محاكاة للذهب (للتجربة الأولية فقط - بدّلها ببيانات MT5 أو GitHub Online)",
}


def load_config(path: str) -> Dict[str, Any]:
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def execute_suite(
    config: Dict[str, Any],
    csv_path: str | None = None,
    online: bool = False,
    days: int = 180,
) -> Dict[str, Any]:
    timeframe = config.get("timeframe", "M15")
    symbol = config.get("symbol", "XAUUSD")

    if csv_path:
        bars, source = load_mt5_csv(csv_path)
    elif online:
        try:
            bars, source = fetch_online_gold(timeframe=timeframe)
        except Exception as exc:
            print(f"[WARN] Online fetch failed ({exc}); falling back to synthetic sample data.", file=sys.stderr)
            bars, source = generate_sample_xauusd_m15(days=days)
    else:
        bars, source = generate_sample_xauusd_m15(days=days)

    cache = IndicatorCache.build(bars)
    strategies = build_strategies(config)

    results = []
    for strat in strategies:
        raw = run_backtest(strat, bars, cache, config)
        results.append(analyze_strategy_result(raw))

    risk_cfg = config.get("risk", {})
    return {
        "meta": {
            "symbol": symbol,
            "timeframe": timeframe,
            "data_source": source,
            "data_source_label_ar": DATA_SOURCE_LABELS_AR.get(source, source),
            "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
            "bars_count": len(bars),
            "date_from": bars[0].time.strftime("%Y-%m-%d %H:%M") if bars else "-",
            "date_to": bars[-1].time.strftime("%Y-%m-%d %H:%M") if bars else "-",
            "initial_balance": float(config.get("initial_balance", 10000.0)),
            "risk_per_trade_pct": float(risk_cfg.get("risk_per_trade_pct", 1.0)),
            "daily_loss_limit_pct": float(risk_cfg.get("daily_loss_limit_pct", 3.0)),
            "max_drawdown_pct": float(risk_cfg.get("max_drawdown_pct", 10.0)),
            "block_extreme_volatility": bool(risk_cfg.get("block_extreme_volatility", False)),
        },
        "strategies": results,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="GoldBot Backtesting Suite (XAUUSD)")
    parser.add_argument("--config", default="config/settings.json", help="Path to settings JSON")
    parser.add_argument("--csv", default=None, help="Path to MT5 exported CSV bars")
    parser.add_argument("--online", action="store_true", help="Fetch live GC=F data via yfinance")
    parser.add_argument("--days", type=int, default=180, help="Days for synthetic sample fallback")
    parser.add_argument("--risk", type=float, default=None, help="Override risk_per_trade_pct")
    parser.add_argument("--daily-limit", type=float, default=None, help="Override daily_loss_limit_pct")
    parser.add_argument("--block-news", action="store_true", help="Enable extreme ATR volatility guard")
    parser.add_argument("--timeframe", default=None, help="Override timeframe (e.g. M15, H1)")
    parser.add_argument("--out-dir", default="dashboard/data", help="Output directory for results.json & results.js")
    args = parser.parse_args()

    config = load_config(args.config)
    if args.risk is not None:
        config.setdefault("risk", {})["risk_per_trade_pct"] = args.risk
    if args.daily_limit is not None:
        config.setdefault("risk", {})["daily_loss_limit_pct"] = args.daily_limit
    if args.block_news:
        config.setdefault("risk", {})["block_extreme_volatility"] = True
    if args.timeframe:
        config["timeframe"] = args.timeframe.upper()

    report = execute_suite(config, csv_path=args.csv, online=args.online, days=args.days)
    write_dashboard_outputs(report, args.out_dir)

    meta = report["meta"]
    print(f"=== GoldBot Backtest Summary ({meta['symbol']} {meta['timeframe']}) ===")
    print(f"Source: {meta['data_source']} | Bars: {meta['bars_count']} | Range: {meta['date_from']} -> {meta['date_to']}")
    print(f"Risk/Trade: {meta['risk_per_trade_pct']}% | Daily Limit: {meta['daily_loss_limit_pct']}% | Block NewsSpike: {meta['block_extreme_volatility']}")
    print("-" * 88)
    print(f"{'Strategy':<20} {'Trades':>7} {'Win%':>7} {'NetPnL$':>10} {'Ret%':>8} {'PF':>6} {'MaxDD%':>8} {'MaxCL':>6}")
    print("-" * 88)
    for s in report["strategies"]:
        k = s["kpis"]
        print(
            f"{s['name']:<20} {k['total_trades']:>7} {k['win_rate']:>6.1f}% "
            f"{k['net_profit']:>10.2f} {k['return_pct']:>7.2f}% {k['profit_factor']:>6.2f} "
            f"{k['max_drawdown_pct']:>7.2f}% {k['max_consecutive_losses']:>6}"
        )
    print("-" * 88)
    print(f"Saved dashboard data to {args.out_dir}/results.json and results.js")


if __name__ == "__main__":
    main()
