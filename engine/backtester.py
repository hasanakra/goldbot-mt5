"""Event-driven bar-by-bar backtester with risk controls and rich trade telemetry."""

from __future__ import annotations

import math
from dataclasses import asdict, dataclass
from datetime import date
from typing import Any, Dict, List, Optional

from .data_loader import Bar
from .strategies import BaseStrategy, IndicatorCache


DAY_NAMES = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]


def classify_session(hour_utc: int) -> str:
    if 0 <= hour_utc <= 6:
        return "Asian"
    if 7 <= hour_utc <= 11:
        return "London"
    if 12 <= hour_utc <= 16:
        return "Overlap"
    if 17 <= hour_utc <= 20:
        return "NewYork"
    return "Rollover"


def classify_volatility(atr_ratio: float) -> str:
    if atr_ratio < 0.75:
        return "Low"
    if atr_ratio < 1.35:
        return "Normal"
    if atr_ratio < 2.2:
        return "High"
    return "NewsSpike"


@dataclass
class TradeRecord:
    id: int
    strategy: str
    direction: str
    entry_time: str
    exit_time: str
    entry_price: float
    exit_price: float
    sl: float
    tp: float
    lots: float
    pnl: float
    r_multiple: float
    exit_reason: str
    hour_utc: int
    day_of_week: str
    session: str
    atr_ratio: float
    volatility_regime: str
    entry_reason: str

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


def _round_step(value: float, step: float, min_val: float, max_val: float) -> float:
    if step <= 0:
        return max(min_val, min(max_val, value))
    steps = math.floor(value / step)
    res = round(steps * step, 2)
    return max(min_val, min(max_val, res))


def run_backtest(
    strategy: BaseStrategy,
    bars: List[Bar],
    cache: IndicatorCache,
    config: Dict[str, Any],
) -> Dict[str, Any]:
    """Run a single strategy across historical bars and return trades & state."""
    strategy.prepare(bars, cache)

    initial_balance = float(config.get("initial_balance", 10000.0))
    risk_cfg = config.get("risk", {})
    risk_pct = float(risk_cfg.get("risk_per_trade_pct", 1.0))
    daily_loss_limit_pct = float(risk_cfg.get("daily_loss_limit_pct", 3.0))
    max_dd_pct = float(risk_cfg.get("max_drawdown_pct", 10.0))
    block_extreme = bool(risk_cfg.get("block_extreme_volatility", False))
    extreme_ratio = float(risk_cfg.get("extreme_atr_ratio", 2.2))
    contract_size = float(risk_cfg.get("contract_size", 100.0))
    min_lot = float(risk_cfg.get("min_lot", 0.01))
    max_lot = float(risk_cfg.get("max_lot", 10.0))
    lot_step = float(risk_cfg.get("lot_step", 0.01))
    slippage = float(risk_cfg.get("slippage_points", 5)) * float(risk_cfg.get("point_value", 0.01))

    balance = initial_balance
    peak_equity = initial_balance
    daily_start_balance = initial_balance
    current_day: Optional[date] = None
    halted_by_dd = False

    open_pos: Optional[Dict[str, Any]] = None
    trades: List[TradeRecord] = []
    equity_points: List[Dict[str, Any]] = []
    trade_id = 0
    skipped_news_spikes = 0
    skipped_daily_limit = 0

    for i, bar in enumerate(bars):
        bar_day = bar.time.date()
        if current_day != bar_day:
            current_day = bar_day
            daily_start_balance = balance

        # 1. Manage open position (SL/TP hit check + Trailing Stop)
        if open_pos is not None:
            direction = open_pos["direction"]
            sl = open_pos["sl"]
            tp = open_pos["tp"]
            exit_price: Optional[float] = None
            exit_reason: Optional[str] = None

            if direction == "BUY":
                hit_sl = bar.low <= sl
                hit_tp = bar.high >= tp
                # Conservative: if both hit in same bar, assume SL hit first
                if hit_sl:
                    exit_price = sl - slippage
                    exit_reason = "TrailingSL" if open_pos["trailed"] else "SL"
                elif hit_tp:
                    exit_price = tp
                    exit_reason = "TP"
            else:
                hit_sl = bar.high >= sl
                hit_tp = bar.low <= tp
                if hit_sl:
                    exit_price = sl + slippage
                    exit_reason = "TrailingSL" if open_pos["trailed"] else "SL"
                elif hit_tp:
                    exit_price = tp
                    exit_reason = "TP"

            if exit_price is not None and exit_reason is not None:
                diff = (exit_price - open_pos["entry_price"]) if direction == "BUY" else (open_pos["entry_price"] - exit_price)
                pnl = diff * open_pos["lots"] * contract_size
                risk_amt = max(open_pos["risk_usd"], 1e-6)
                r_mult = pnl / risk_amt
                balance += pnl
                if balance > peak_equity:
                    peak_equity = balance

                trade_id += 1
                trades.append(
                    TradeRecord(
                        id=trade_id,
                        strategy=strategy.key,
                        direction=direction,
                        entry_time=open_pos["entry_time"],
                        exit_time=bar.time.strftime("%Y-%m-%d %H:%M"),
                        entry_price=round(open_pos["entry_price"], 2),
                        exit_price=round(exit_price, 2),
                        sl=round(open_pos["initial_sl"], 2),
                        tp=round(open_pos["tp"], 2),
                        lots=open_pos["lots"],
                        pnl=round(pnl, 2),
                        r_multiple=round(r_mult, 2),
                        exit_reason=exit_reason,
                        hour_utc=open_pos["hour_utc"],
                        day_of_week=open_pos["day_of_week"],
                        session=open_pos["session"],
                        atr_ratio=round(open_pos["atr_ratio"], 2),
                        volatility_regime=open_pos["volatility_regime"],
                        entry_reason=open_pos["entry_reason"],
                    )
                )
                dd_pct = 0.0 if peak_equity <= 0 else (peak_equity - balance) / peak_equity * 100.0
                equity_points.append(
                    {
                        "time": bar.time.strftime("%Y-%m-%d %H:%M"),
                        "equity": round(balance, 2),
                        "drawdown_pct": round(dd_pct, 2),
                    }
                )
                open_pos = None
            else:
                # Update ATR trailing stop if enabled
                t_mult = open_pos["trailing_atr_mult"]
                atr_val = cache.atr14[i]
                if t_mult > 0 and atr_val is not None and atr_val > 0:
                    if direction == "BUY":
                        new_sl = bar.close - atr_val * t_mult
                        if new_sl > open_pos["sl"] and new_sl > open_pos["entry_price"]:
                            open_pos["sl"] = round(new_sl, 2)
                            open_pos["trailed"] = True
                    else:
                        new_sl = bar.close + atr_val * t_mult
                        if new_sl < open_pos["sl"] and new_sl < open_pos["entry_price"]:
                            open_pos["sl"] = round(new_sl, 2)
                            open_pos["trailed"] = True

        # 2. Risk circuit breakers before opening new trades
        if open_pos is None and not halted_by_dd:
            overall_dd = 0.0 if peak_equity <= 0 else (peak_equity - balance) / peak_equity * 100.0
            if max_dd_pct > 0 and overall_dd >= max_dd_pct:
                halted_by_dd = True
                continue

            daily_loss_pct = 0.0 if daily_start_balance <= 0 else (daily_start_balance - balance) / daily_start_balance * 100.0
            if daily_loss_limit_pct > 0 and daily_loss_pct >= daily_loss_limit_pct:
                skipped_daily_limit += 1
                continue

            # 3. Evaluate strategy signal
            sig = strategy.evaluate(i, bars, cache)
            if sig is None:
                continue

            atr_val = cache.atr14[i] or 0.0
            atr_avg = cache.atr_sma20[i] or atr_val or 1.0
            atr_ratio = atr_val / atr_avg if atr_avg > 0 else 1.0
            vol_regime = classify_volatility(atr_ratio)

            if block_extreme and atr_ratio >= extreme_ratio:
                skipped_news_spikes += 1
                continue

            entry_price = (bar.close + slippage) if sig.direction == "BUY" else (bar.close - slippage)
            sl_dist = abs(entry_price - sig.sl_price)
            if sl_dist <= 0.1:
                continue

            risk_usd = balance * (risk_pct / 100.0)
            raw_lots = risk_usd / (sl_dist * contract_size)
            lots = _round_step(raw_lots, lot_step, min_lot, max_lot)
            actual_risk_usd = lots * sl_dist * contract_size

            open_pos = {
                "direction": sig.direction,
                "entry_time": bar.time.strftime("%Y-%m-%d %H:%M"),
                "entry_price": entry_price,
                "initial_sl": sig.sl_price,
                "sl": sig.sl_price,
                "tp": sig.tp_price,
                "lots": lots,
                "risk_usd": actual_risk_usd,
                "trailing_atr_mult": sig.trailing_atr_mult,
                "trailed": False,
                "hour_utc": bar.time.hour,
                "day_of_week": DAY_NAMES[bar.time.weekday()],
                "session": classify_session(bar.time.hour),
                "atr_ratio": atr_ratio,
                "volatility_regime": vol_regime,
                "entry_reason": sig.reason,
            }

    # Close any remaining open position at end of data
    if open_pos is not None and bars:
        last_bar = bars[-1]
        direction = open_pos["direction"]
        exit_price = last_bar.close
        diff = (exit_price - open_pos["entry_price"]) if direction == "BUY" else (open_pos["entry_price"] - exit_price)
        pnl = diff * open_pos["lots"] * contract_size
        r_mult = pnl / max(open_pos["risk_usd"], 1e-6)
        balance += pnl
        if balance > peak_equity:
            peak_equity = balance
        trade_id += 1
        trades.append(
            TradeRecord(
                id=trade_id,
                strategy=strategy.key,
                direction=direction,
                entry_time=open_pos["entry_time"],
                exit_time=last_bar.time.strftime("%Y-%m-%d %H:%M"),
                entry_price=round(open_pos["entry_price"], 2),
                exit_price=round(exit_price, 2),
                sl=round(open_pos["initial_sl"], 2),
                tp=round(open_pos["tp"], 2),
                lots=open_pos["lots"],
                pnl=round(pnl, 2),
                r_multiple=round(r_mult, 2),
                exit_reason="EndOfData",
                hour_utc=open_pos["hour_utc"],
                day_of_week=open_pos["day_of_week"],
                session=open_pos["session"],
                atr_ratio=round(open_pos["atr_ratio"], 2),
                volatility_regime=open_pos["volatility_regime"],
                entry_reason=open_pos["entry_reason"],
            )
        )
        dd_pct = 0.0 if peak_equity <= 0 else (peak_equity - balance) / peak_equity * 100.0
        equity_points.append(
            {
                "time": last_bar.time.strftime("%Y-%m-%d %H:%M"),
                "equity": round(balance, 2),
                "drawdown_pct": round(dd_pct, 2),
            }
        )

    return {
        "key": strategy.key,
        "name": strategy.display_name,
        "name_ar": strategy.display_name_ar,
        "description_ar": strategy.description_ar,
        "initial_balance": initial_balance,
        "final_balance": round(balance, 2),
        "halted_by_dd": halted_by_dd,
        "skipped_news_spikes": skipped_news_spikes,
        "skipped_daily_limit": skipped_daily_limit,
        "trades": [t.to_dict() for t in trades],
        "equity_curve": equity_points,
    }
