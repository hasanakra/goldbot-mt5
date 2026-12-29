"""The three modular Gold (XAUUSD) trading strategies mirrored identically in MQL5."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from typing import Any, Dict, List, Optional

from .data_loader import Bar
from .indicators import adx, atr, bollinger_bands, ema, rolling_mean_optional, rsi


@dataclass
class Signal:
    direction: str  # "BUY" or "SELL"
    sl_price: float
    tp_price: float
    trailing_atr_mult: float
    reason: str


@dataclass
class IndicatorCache:
    closes: List[float]
    highs: List[float]
    lows: List[float]
    atr14: List[Optional[float]]
    atr_sma20: List[Optional[float]]
    ema_cache: Dict[int, List[Optional[float]]]
    rsi_cache: Dict[int, List[Optional[float]]]
    adx_cache: Dict[int, List[Optional[float]]]
    bb_cache: Dict[tuple[int, float], tuple[List[Optional[float]], List[Optional[float]], List[Optional[float]]]]

    @classmethod
    def build(cls, bars: List[Bar]) -> "IndicatorCache":
        closes = [b.close for b in bars]
        highs = [b.high for b in bars]
        lows = [b.low for b in bars]
        atr14 = atr(highs, lows, closes, 14)
        atr_sma20 = rolling_mean_optional(atr14, 20)
        return cls(
            closes=closes,
            highs=highs,
            lows=lows,
            atr14=atr14,
            atr_sma20=atr_sma20,
            ema_cache={},
            rsi_cache={},
            adx_cache={},
            bb_cache={},
        )

    def get_ema(self, period: int) -> List[Optional[float]]:
        if period not in self.ema_cache:
            self.ema_cache[period] = ema(self.closes, period)
        return self.ema_cache[period]

    def get_rsi(self, period: int) -> List[Optional[float]]:
        if period not in self.rsi_cache:
            self.rsi_cache[period] = rsi(self.closes, period)
        return self.rsi_cache[period]

    def get_adx(self, period: int) -> List[Optional[float]]:
        if period not in self.adx_cache:
            self.adx_cache[period] = adx(self.highs, self.lows, self.closes, period)
        return self.adx_cache[period]

    def get_bb(self, period: int, deviation: float):
        key = (period, deviation)
        if key not in self.bb_cache:
            self.bb_cache[key] = bollinger_bands(self.closes, period, deviation)
        return self.bb_cache[key]


class BaseStrategy:
    key: str = "base"
    display_name: str = "Base Strategy"
    display_name_ar: str = "استراتيجية أساسية"
    description_ar: str = ""

    def __init__(self, params: Dict[str, Any]):
        self.params = params

    def prepare(self, bars: List[Bar], cache: IndicatorCache) -> None:
        pass

    def evaluate(self, idx: int, bars: List[Bar], cache: IndicatorCache) -> Optional[Signal]:
        raise NotImplementedError


class SessionBreakoutStrategy(BaseStrategy):
    key = "session_breakout"
    display_name = "Session Breakout"
    display_name_ar = "كسر جلسة آسيا (لندن/نيويورك)"
    description_ar = "يحدد أعلى وأدنى سعر للجلسة الآسيوية (00:00–06:59 UTC) ويدخل عند الكسر في لندن/التداخل مع فلتر اتجاه EMA200 ووقف خسارة ATR."

    def __init__(self, params: Dict[str, Any]):
        super().__init__(params)
        self._asian_high: Dict[date, float] = {}
        self._asian_low: Dict[date, float] = {}
        self._traded_days: set[tuple[date, str]] = set()

    def prepare(self, bars: List[Bar], cache: IndicatorCache) -> None:
        self._asian_high.clear()
        self._asian_low.clear()
        self._traded_days.clear()
        start_h = int(self.params.get("asian_start_hour", 0))
        end_h = int(self.params.get("asian_end_hour", 6))
        for b in bars:
            h = b.time.hour
            if start_h <= h <= end_h:
                d = b.time.date()
                if d not in self._asian_high:
                    self._asian_high[d] = b.high
                    self._asian_low[d] = b.low
                else:
                    if b.high > self._asian_high[d]:
                        self._asian_high[d] = b.high
                    if b.low < self._asian_low[d]:
                        self._asian_low[d] = b.low

    def evaluate(self, idx: int, bars: List[Bar], cache: IndicatorCache) -> Optional[Signal]:
        if idx < 2:
            return None
        bar = bars[idx]
        prev = bars[idx - 1]
        h = bar.time.hour
        trade_start = int(self.params.get("trade_start_hour", 7))
        trade_end = int(self.params.get("trade_end_hour", 16))
        if not (trade_start <= h <= trade_end):
            return None

        d = bar.time.date()
        if d not in self._asian_high or d not in self._asian_low:
            return None

        ema_period = int(self.params.get("ema_period", 200))
        ema_val = cache.get_ema(ema_period)[idx]
        atr_val = cache.atr14[idx]
        if ema_val is None or atr_val is None or atr_val <= 0:
            return None

        rng_high = self._asian_high[d]
        rng_low = self._asian_low[d]
        rng_size = rng_high - rng_low

        min_mult = float(self.params.get("min_range_atr_mult", 0.8))
        max_mult = float(self.params.get("max_range_atr_mult", 6.0))
        if rng_size < atr_val * min_mult or rng_size > atr_val * max_mult:
            return None

        buf = atr_val * float(self.params.get("buffer_atr_mult", 0.1))
        sl_mult = float(self.params.get("sl_atr_mult", 1.5))
        tp_mult = float(self.params.get("tp_atr_mult", 2.5))
        trail_mult = float(self.params.get("trailing_atr_mult", 1.8))

        # Upward breakout above Asian High + EMA200 bullish filter
        if (
            (d, "BUY") not in self._traded_days
            and prev.close <= rng_high + buf
            and bar.close > rng_high + buf
            and bar.close > ema_val
        ):
            self._traded_days.add((d, "BUY"))
            return Signal(
                direction="BUY",
                sl_price=round(bar.close - atr_val * sl_mult, 2),
                tp_price=round(bar.close + atr_val * tp_mult, 2),
                trailing_atr_mult=trail_mult,
                reason="AsianHighBreakout+EMA200",
            )

        # Downward breakout below Asian Low + EMA200 bearish filter
        if (
            (d, "SELL") not in self._traded_days
            and prev.close >= rng_low - buf
            and bar.close < rng_low - buf
            and bar.close < ema_val
        ):
            self._traded_days.add((d, "SELL"))
            return Signal(
                direction="SELL",
                sl_price=round(bar.close + atr_val * sl_mult, 2),
                tp_price=round(bar.close - atr_val * tp_mult, 2),
                trailing_atr_mult=trail_mult,
                reason="AsianLowBreakout+EMA200",
            )

        return None


class TrendPullbackStrategy(BaseStrategy):
    key = "trend_pullback"
    display_name = "Trend Pullback"
    display_name_ar = "تتبع الاتجاه والارتداد (EMA + RSI)"
    description_ar = "يدخل مع الاتجاه العام (EMA50 فوق/تحت EMA200) بعد ارتداد مؤشر RSI عن مناطق التشبع مع وقف متحرك ATR."

    def evaluate(self, idx: int, bars: List[Bar], cache: IndicatorCache) -> Optional[Signal]:
        if idx < 2:
            return None
        bar = bars[idx]
        prev = bars[idx - 1]
        h = bar.time.hour
        trade_start = int(self.params.get("trade_start_hour", 0))
        trade_end = int(self.params.get("trade_end_hour", 23))
        if not (trade_start <= h <= trade_end):
            return None

        fast_p = int(self.params.get("fast_ema", 50))
        slow_p = int(self.params.get("slow_ema", 200))
        rsi_p = int(self.params.get("rsi_period", 14))

        fast_ema = cache.get_ema(fast_p)[idx]
        slow_ema = cache.get_ema(slow_p)[idx]
        rsi_now = cache.get_rsi(rsi_p)[idx]
        rsi_prev = cache.get_rsi(rsi_p)[idx - 1]
        atr_val = cache.atr14[idx]

        if any(v is None for v in (fast_ema, slow_ema, rsi_now, rsi_prev, atr_val)):
            return None
        if atr_val <= 0:
            return None

        buy_lvl = float(self.params.get("rsi_buy_level", 42.0))
        sell_lvl = float(self.params.get("rsi_sell_level", 58.0))
        sl_mult = float(self.params.get("sl_atr_mult", 1.5))
        tp_mult = float(self.params.get("tp_atr_mult", 2.5))
        trail_mult = float(self.params.get("trailing_atr_mult", 1.5))

        # Uptrend pullback bounce
        if fast_ema > slow_ema and rsi_prev <= buy_lvl and rsi_now > buy_lvl and bar.close > prev.close:
            return Signal(
                direction="BUY",
                sl_price=round(bar.close - atr_val * sl_mult, 2),
                tp_price=round(bar.close + atr_val * tp_mult, 2),
                trailing_atr_mult=trail_mult,
                reason="Uptrend+RSIPullback",
            )

        # Downtrend pullback rejection
        if fast_ema < slow_ema and rsi_prev >= sell_lvl and rsi_now < sell_lvl and bar.close < prev.close:
            return Signal(
                direction="SELL",
                sl_price=round(bar.close + atr_val * sl_mult, 2),
                tp_price=round(bar.close - atr_val * tp_mult, 2),
                trailing_atr_mult=trail_mult,
                reason="Downtrend+RSIPullback",
            )

        return None


class MeanReversionStrategy(BaseStrategy):
    key = "mean_reversion"
    display_name = "Mean Reversion"
    display_name_ar = "الارتداد السعري (Bollinger + RSI + ADX)"
    description_ar = "يستغل التشبعات السعرية خارج البولنجر باند مع تأكيد RSI في الأسواق العرضية فقط (ADX < 28)."

    def evaluate(self, idx: int, bars: List[Bar], cache: IndicatorCache) -> Optional[Signal]:
        if idx < 2:
            return None
        bar = bars[idx]
        h = bar.time.hour
        trade_start = int(self.params.get("trade_start_hour", 0))
        trade_end = int(self.params.get("trade_end_hour", 23))
        if not (trade_start <= h <= trade_end):
            return None

        bb_p = int(self.params.get("bb_period", 20))
        bb_dev = float(self.params.get("bb_deviation", 2.0))
        rsi_p = int(self.params.get("rsi_period", 14))
        adx_p = int(self.params.get("adx_period", 14))

        upper_l, _, lower_l = cache.get_bb(bb_p, bb_dev)
        upper = upper_l[idx]
        lower = lower_l[idx]
        rsi_now = cache.get_rsi(rsi_p)[idx]
        adx_now = cache.get_adx(adx_p)[idx]
        atr_val = cache.atr14[idx]

        if any(v is None for v in (upper, lower, rsi_now, adx_now, atr_val)):
            return None
        if atr_val <= 0:
            return None

        adx_max = float(self.params.get("adx_max", 28.0))
        if adx_now >= adx_max:
            return None

        os_lvl = float(self.params.get("rsi_oversold", 30.0))
        ob_lvl = float(self.params.get("rsi_overbought", 70.0))
        sl_mult = float(self.params.get("sl_atr_mult", 1.5))
        tp_mult = float(self.params.get("tp_atr_mult", 2.0))
        trail_mult = float(self.params.get("trailing_atr_mult", 0.0))

        # Oversold reversion buy
        if bar.close < lower and rsi_now <= os_lvl:
            return Signal(
                direction="BUY",
                sl_price=round(bar.close - atr_val * sl_mult, 2),
                tp_price=round(bar.close + atr_val * tp_mult, 2),
                trailing_atr_mult=trail_mult,
                reason="BB_Lower+RSI_Oversold",
            )

        # Overbought reversion sell
        if bar.close > upper and rsi_now >= ob_lvl:
            return Signal(
                direction="SELL",
                sl_price=round(bar.close + atr_val * sl_mult, 2),
                tp_price=round(bar.close - atr_val * tp_mult, 2),
                trailing_atr_mult=trail_mult,
                reason="BB_Upper+RSI_Overbought",
            )

        return None


def build_strategies(config: Dict[str, Any]) -> List[BaseStrategy]:
    strat_cfg = config.get("strategies", {})
    out: List[BaseStrategy] = []
    registry = [
        ("session_breakout", SessionBreakoutStrategy),
        ("trend_pullback", TrendPullbackStrategy),
        ("mean_reversion", MeanReversionStrategy),
    ]
    for key, cls in registry:
        params = strat_cfg.get(key, {})
        if params.get("enabled", True):
            out.append(cls(params))
    return out
