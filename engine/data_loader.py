"""Data loading for MT5 CSV exports, online Yahoo Finance (GC=F), and sample XAUUSD."""

from __future__ import annotations

import csv
import math
import random
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import List, Tuple


@dataclass
class Bar:
    time: datetime
    open: float
    high: float
    low: float
    close: float
    volume: float = 0.0


def _parse_dt(text: str) -> datetime:
    text = text.strip()
    formats = [
        "%Y.%m.%d %H:%M:%S",
        "%Y.%m.%d %H:%M",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%d %H:%M",
        "%Y-%m-%dT%H:%M:%S",
        "%Y-%m-%dT%H:%M:%SZ",
        "%Y-%m-%d",
        "%Y.%m.%d",
    ]
    for fmt in formats:
        try:
            dt = datetime.strptime(text, fmt)
            return dt.replace(tzinfo=timezone.utc)
        except ValueError:
            continue
    # Fallback ISO parsing
    iso = text.replace("Z", "+00:00")
    dt = datetime.fromisoformat(iso)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def load_mt5_csv(path: str) -> Tuple[List[Bar], str]:
    """Load OHLC bars from an MT5 tab/comma exported CSV file."""
    with open(path, "r", encoding="utf-8-sig", newline="") as f:
        sample = f.read(2048)
        f.seek(0)
        delimiter = "\t" if sample.count("\t") > sample.count(",") else ","
        reader = csv.DictReader(f, delimiter=delimiter)
        if not reader.fieldnames:
            raise ValueError(f"Empty CSV header in {path}")
        cols = {c.strip().strip("<>").lower(): c for c in reader.fieldnames}

        bars: List[Bar] = []
        for row in reader:
            if "date" in cols and "time" in cols:
                dt = _parse_dt(f"{row[cols['date']]} {row[cols['time']]}")
            elif "datetime" in cols:
                dt = _parse_dt(row[cols["datetime"]])
            elif "time" in cols:
                dt = _parse_dt(row[cols["time"]])
            elif "date" in cols:
                dt = _parse_dt(row[cols["date"]])
            else:
                raise ValueError(f"No date/time columns found in {path}: {reader.fieldnames}")

            o = float(row[cols["open"]])
            h = float(row[cols["high"]])
            l = float(row[cols["low"]])
            c = float(row[cols["close"]])
            vol = 0.0
            for vkey in ("tickvol", "vol", "volume"):
                if vkey in cols and row[cols[vkey]].strip() != "":
                    vol = float(row[cols[vkey]])
                    break
            bars.append(Bar(time=dt, open=o, high=h, low=l, close=c, volume=vol))

    bars.sort(key=lambda b: b.time)
    if not bars:
        raise ValueError(f"No bars loaded from {path}")
    return bars, "mt5_csv"


def _tf_to_yf_interval(timeframe: str) -> Tuple[str, str]:
    tf = timeframe.upper()
    mapping = {
        "M5": ("5m", "60d"),
        "M15": ("15m", "60d"),
        "M30": ("30m", "60d"),
        "H1": ("1h", "730d"),
        "H4": ("1h", "730d"),
        "D1": ("1d", "5y"),
    }
    return mapping.get(tf, ("15m", "60d"))


def fetch_online_gold(timeframe: str = "M15", period: str | None = None) -> Tuple[List[Bar], str]:
    """Fetch Gold futures (GC=F) OHLC bars online using optional yfinance."""
    import yfinance as yf  # type: ignore

    interval, default_period = _tf_to_yf_interval(timeframe)
    use_period = period or default_period
    df = yf.download("GC=F", period=use_period, interval=interval, progress=False, auto_adjust=False)
    if df is None or df.empty:
        raise RuntimeError("yfinance returned empty data for GC=F")

    bars: List[Bar] = []
    # Handle MultiIndex columns returned by newer yfinance versions
    has_multi = hasattr(df.columns, "levels")
    for idx, row in df.iterrows():
        dt = idx.to_pydatetime()
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        else:
            dt = dt.astimezone(timezone.utc)

        def get_val(name: str) -> float:
            val = row[(name, "GC=F")] if has_multi else row[name]
            return float(val)

        o = get_val("Open")
        h = get_val("High")
        l = get_val("Low")
        c = get_val("Close")
        v = get_val("Volume")
        if any(math.isnan(x) for x in (o, h, l, c)):
            continue
        bars.append(Bar(time=dt, open=o, high=h, low=l, close=c, volume=0.0 if math.isnan(v) else v))

    bars.sort(key=lambda b: b.time)
    if not bars:
        raise RuntimeError("No valid bars parsed from yfinance GC=F")
    return bars, "yfinance_gc_f"


def generate_sample_xauusd_m15(days: int = 180, seed: int = 42) -> Tuple[List[Bar], str]:
    """Generate deterministic realistic XAUUSD M15 OHLC bars for offline verification.

    Includes:
    - Asian session tight consolidation ranges (00:00-06:59 UTC)
    - London & Overlap directional breakouts (07:00-16:00 UTC)
    - Alternating multi-day trend and mean-reverting range regimes
    - Periodic high-volatility news spikes around 12:30-14:30 UTC (Wed/Thu/Fri)
    """
    rng = random.Random(seed)
    start_dt = datetime(2026, 6, 1, 0, 0, tzinfo=timezone.utc)
    price = 2320.0
    bars: List[Bar] = []

    regime_days_left = 0
    regime = "range"
    trend_dir = 1.0
    daily_bias = 0.0

    for day_idx in range(days):
        day_dt = start_dt + timedelta(days=day_idx)
        weekday = day_dt.weekday()  # 0=Mon .. 6=Sun
        if weekday >= 5:
            continue

        if regime_days_left <= 0:
            regime = rng.choices(["trend", "range"], weights=[0.55, 0.45])[0]
            regime_days_left = rng.randint(4, 10)
            trend_dir = rng.choice([1.0, -1.0])
        regime_days_left -= 1

        if regime == "trend":
            daily_bias = trend_dir * rng.uniform(0.06, 0.14)
        else:
            daily_bias = rng.uniform(-0.04, 0.04)

        day_anchor = price
        news_day = weekday in (2, 3, 4) and rng.random() < 0.55
        news_bar_hour = rng.choice([12, 13, 14])
        news_bar_min = rng.choice([0, 30])

        for slot in range(96):  # 96 x 15m = 24h
            dt = day_dt + timedelta(minutes=slot * 15)
            hour = dt.hour
            minute = dt.minute

            # Base volatility by trading session
            if 0 <= hour <= 6:
                vol = 0.95  # Asian quiet range
                drift = -0.04 * (price - day_anchor)
            elif 7 <= hour <= 11:
                vol = 2.05  # London active
                drift = daily_bias * (1.2 if regime == "trend" else 0.3)
            elif 12 <= hour <= 16:
                vol = 2.75  # London/NY Overlap
                drift = daily_bias * (1.5 if regime == "trend" else -0.15)
            elif 17 <= hour <= 20:
                vol = 1.65  # Late NY
                drift = daily_bias * 0.4
            else:
                vol = 0.85  # Rollover
                drift = -0.03 * (price - day_anchor)

            # In ranging regime, softly pull back toward day anchor
            if regime == "range" and 7 <= hour <= 20:
                drift += -0.055 * (price - day_anchor)

            # Periodic news spike (high volatility whipsaw)
            is_news_spike = news_day and hour == news_bar_hour and minute == news_bar_min
            if is_news_spike:
                spike_move = rng.choice([-1.0, 1.0]) * rng.uniform(10.0, 22.0)
                o = price
                c = o + spike_move * rng.uniform(0.15, 0.85)
                wick_up = abs(spike_move) * rng.uniform(0.35, 0.75)
                wick_dn = abs(spike_move) * rng.uniform(0.35, 0.75)
                h = max(o, c) + wick_up
                l = min(o, c) - wick_dn
            else:
                o = price
                change = rng.gauss(drift, vol)
                c = o + change
                wick_up = abs(rng.gauss(0.0, vol * 0.55))
                wick_dn = abs(rng.gauss(0.0, vol * 0.55))
                h = max(o, c) + wick_up
                l = min(o, c) - wick_dn

            # Keep Gold price realistic
            c = max(1800.0, min(4000.0, c))
            h = max(h, o, c)
            l = min(l, o, c)

            bars.append(
                Bar(
                    time=dt,
                    open=round(o, 2),
                    high=round(h, 2),
                    low=round(l, 2),
                    close=round(c, 2),
                    volume=round(rng.uniform(120, 1800) * (3.5 if is_news_spike else 1.0), 0),
                )
            )
            price = c

    return bars, "synthetic_sample"
