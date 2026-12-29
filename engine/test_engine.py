"""Unit tests for the GoldBot Python backtesting, analytics, and MT5 importer engine."""

from __future__ import annotations

import json
import os
import tempfile
import unittest

from engine.data_loader import generate_sample_xauusd_m15
from engine.indicators import adx, atr, bollinger_bands, ema, rsi, sma
from engine.mt5_report_importer import import_mt5_trades_csv
from engine.run_backtest import execute_suite, load_config


class TestGoldBotEngine(unittest.TestCase):
    def test_indicators_sanity(self) -> None:
        bars, source = generate_sample_xauusd_m15(days=20, seed=7)
        self.assertEqual(source, "synthetic_sample")
        self.assertGreater(len(bars), 500)

        closes = [b.close for b in bars]
        highs = [b.high for b in bars]
        lows = [b.low for b in bars]

        sma_vals = sma(closes, 20)
        ema_vals = ema(closes, 20)
        rsi_vals = rsi(closes, 14)
        atr_vals = atr(highs, lows, closes, 14)
        upper, mid, lower = bollinger_bands(closes, 20, 2.0)
        adx_vals = adx(highs, lows, closes, 14)

        self.assertIsNotNone(sma_vals[-1])
        self.assertIsNotNone(ema_vals[-1])
        self.assertIsNotNone(rsi_vals[-1])
        self.assertTrue(0.0 <= rsi_vals[-1] <= 100.0)
        self.assertGreater(atr_vals[-1], 0.0)
        self.assertGreater(upper[-1], mid[-1])
        self.assertLess(lower[-1], mid[-1])
        self.assertIsNotNone(adx_vals[-1])
        self.assertTrue(0.0 <= adx_vals[-1] <= 100.0)

    def test_full_suite_and_schema(self) -> None:
        cfg = load_config("config/settings.json")
        report = execute_suite(cfg, days=180)
        self.assertIn("meta", report)
        self.assertEqual(len(report["strategies"]), 3)

        required_keys = {
            "key",
            "name",
            "kpis",
            "by_hour",
            "by_session",
            "by_day",
            "by_volatility",
            "by_direction",
            "by_exit_reason",
            "equity_curve",
            "diagnosis",
            "trades",
        }
        for s in report["strategies"]:
            self.assertTrue(required_keys.issubset(set(s.keys())))
            self.assertGreater(s["kpis"]["total_trades"], 0, f"{s['name']} generated 0 trades")
            self.assertEqual(len(s["by_hour"]), 24)
            self.assertEqual(len(s["by_session"]), 5)
            self.assertEqual(len(s["by_day"]), 5)
            self.assertEqual(len(s["by_volatility"]), 4)
            self.assertGreater(len(s["diagnosis"]), 0)

    def test_mt5_csv_importer(self) -> None:
        sample_csv = (
            "ticket,strategy,symbol,direction,entry_time,exit_time,entry_price,exit_price,"
            "sl,tp,lots,pnl,exit_reason,hour_utc,session,atr_ratio\n"
            "1001,session_breakout,XAUUSD,BUY,2026.12.01 08:15,2026.12.01 10:30,2350.00,2358.00,"
            "2345.00,2358.00,0.20,160.00,TP,8,London,1.10\n"
            "1002,session_breakout,XAUUSD,SELL,2026.12.02 13:30,2026.12.02 13:45,2360.00,2365.00,"
            "2365.00,2350.00,0.20,-100.00,SL,13,Overlap,2.50\n"
        )
        with tempfile.NamedTemporaryFile("w", suffix=".csv", delete=False, encoding="utf-8") as tmp:
            tmp.write(sample_csv)
            tmp_path = tmp.name

        try:
            report = import_mt5_trades_csv(tmp_path, initial_balance=10000.0)
            self.assertEqual(report["meta"]["data_source"], "mt5_live_log")
            self.assertEqual(len(report["strategies"]), 1)
            strat = report["strategies"][0]
            self.assertEqual(strat["kpis"]["total_trades"], 2)
            self.assertAlmostEqual(strat["kpis"]["net_profit"], 60.0, places=2)
            spike = next(v for v in strat["by_volatility"] if v["key"] == "NewsSpike")
            self.assertEqual(spike["trades"], 1)
        finally:
            os.remove(tmp_path)

    def test_dashboard_output_files_exist(self) -> None:
        self.assertTrue(os.path.exists("dashboard/data/results.json"))
        self.assertTrue(os.path.exists("dashboard/data/results.js"))
        with open("dashboard/data/results.json", "r", encoding="utf-8") as f:
            data = json.load(f)
        self.assertEqual(len(data["strategies"]), 3)


if __name__ == "__main__":
    unittest.main()
