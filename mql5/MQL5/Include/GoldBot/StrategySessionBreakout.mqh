//+------------------------------------------------------------------+
//|                                      StrategySessionBreakout.mqh |
//|                    Asian Range Breakout + EMA200 + ATR SL/TP     |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_STRAT_SESSION_BREAKOUT_MQH__
#define __GOLDBOT_STRAT_SESSION_BREAKOUT_MQH__

#include "StrategyBase.mqh"

class CStrategySessionBreakout : public CStrategyBase
{
private:
   int      m_ema_handle;
   datetime m_last_buy_day;
   datetime m_last_sell_day;

   bool CalcAsianRange(datetime target_utc_date, double &rng_high, double &rng_low) const
   {
      rng_high = -1.0;
      rng_low  = DBL_MAX;
      bool found = false;

      int tf_secs  = PeriodSeconds(m_cfg.timeframe);
      int tf_mins  = MathMax(1, tf_secs / 60);
      int lookback = MathMax(200, (24 * 60) / tf_mins + 20);
      for(int i = 1; i < lookback; i++)
      {
         datetime bt = iTime(m_cfg.symbol, m_cfg.timeframe, i);
         if(bt == 0) break;
         datetime bd = GetUtcDate(bt);
         if(bd < target_utc_date) break;
         if(bd > target_utc_date) continue;

         int h = GetUtcHour(bt);
         if(h >= m_cfg.sb_asian_start_hour && h <= m_cfg.sb_asian_end_hour)
         {
            double hi = iHigh(m_cfg.symbol, m_cfg.timeframe, i);
            double lo = iLow(m_cfg.symbol, m_cfg.timeframe, i);
            if(hi > rng_high) rng_high = hi;
            if(lo < rng_low)  rng_low  = lo;
            found = true;
         }
      }
      return found && (rng_high > rng_low);
   }

public:
   CStrategySessionBreakout() : m_ema_handle(INVALID_HANDLE), m_last_buy_day(0), m_last_sell_day(0) {}

   virtual bool Init(const SBotConfig &cfg) override
   {
      if(!CStrategyBase::Init(cfg)) return false;
      m_ema_handle = iMA(m_cfg.symbol, m_cfg.timeframe, m_cfg.sb_ema_period, 0, MODE_EMA, PRICE_CLOSE);
      return (m_ema_handle != INVALID_HANDLE);
   }

   virtual void Deinit() override
   {
      if(m_ema_handle != INVALID_HANDLE)
      {
         IndicatorRelease(m_ema_handle);
         m_ema_handle = INVALID_HANDLE;
      }
      CStrategyBase::Deinit();
   }

   virtual string Name() const override { return "Session Breakout"; }
   virtual string Key() const override  { return "session_breakout"; }

   virtual bool Evaluate(STradeSignal &sig) override
   {
      sig.Reset();
      datetime bar_time = iTime(m_cfg.symbol, m_cfg.timeframe, 1);
      int hour_utc = GetUtcHour(bar_time);
      if(hour_utc < m_cfg.sb_trade_start_hour || hour_utc > m_cfg.sb_trade_end_hour)
         return false;

      datetime today = GetUtcDate(bar_time);
      double rng_high = 0.0, rng_low = 0.0;
      if(!CalcAsianRange(today, rng_high, rng_low))
         return false;

      double atr_val = GetBufVal(m_atr_handle, 0, 1);
      double ema_val = GetBufVal(m_ema_handle, 0, 1);
      if(atr_val == EMPTY_VALUE || ema_val == EMPTY_VALUE || atr_val <= 0.0)
         return false;

      double rng_size = rng_high - rng_low;
      if(rng_size < atr_val * m_cfg.sb_min_range_atr_mult || rng_size > atr_val * m_cfg.sb_max_range_atr_mult)
         return false;

      double close1 = iClose(m_cfg.symbol, m_cfg.timeframe, 1);
      double close2 = iClose(m_cfg.symbol, m_cfg.timeframe, 2);
      double buf    = atr_val * m_cfg.sb_buffer_atr_mult;
      int    digits = (int)SymbolInfoInteger(m_cfg.symbol, SYMBOL_DIGITS);

      if(m_last_buy_day != today && close2 <= rng_high + buf && close1 > rng_high + buf && close1 > ema_val)
      {
         m_last_buy_day        = today;
         sig.direction         = SIGNAL_BUY;
         sig.sl_price          = NormalizeDouble(close1 - atr_val * m_cfg.sb_sl_atr_mult, digits);
         sig.tp_price          = NormalizeDouble(close1 + atr_val * m_cfg.sb_tp_atr_mult, digits);
         sig.trailing_atr_mult = m_cfg.sb_trailing_atr_mult;
         sig.reason            = "AsianHighBreakout+EMA200";
         return true;
      }

      if(m_last_sell_day != today && close2 >= rng_low - buf && close1 < rng_low - buf && close1 < ema_val)
      {
         m_last_sell_day       = today;
         sig.direction         = SIGNAL_SELL;
         sig.sl_price          = NormalizeDouble(close1 + atr_val * m_cfg.sb_sl_atr_mult, digits);
         sig.tp_price          = NormalizeDouble(close1 - atr_val * m_cfg.sb_tp_atr_mult, digits);
         sig.trailing_atr_mult = m_cfg.sb_trailing_atr_mult;
         sig.reason            = "AsianLowBreakout+EMA200";
         return true;
      }

      return false;
   }

   virtual string Diagnostics() const override
   {
      datetime bar_time = iTime(m_cfg.symbol, m_cfg.timeframe, 1);
      int hour_utc      = GetUtcHour(bar_time);
      datetime today    = GetUtcDate(bar_time);
      double rng_high = 0.0, rng_low = 0.0;
      bool has_rng = CalcAsianRange(today, rng_high, rng_low);
      double ema_val = GetBufVal(m_ema_handle, 0, 1);
      string win_str = (hour_utc >= m_cfg.sb_trade_start_hour && hour_utc <= m_cfg.sb_trade_end_hour)
                       ? "IN_WINDOW"
                       : StringFormat("OUT_OF_WINDOW (now %02d UTC, trade %02d-%02d UTC)",
                                      hour_utc, m_cfg.sb_trade_start_hour, m_cfg.sb_trade_end_hour);
      if(!has_rng)
         return StringFormat("%s | Asian range not ready yet", win_str);
      return StringFormat("%s | Asian=[%.2f..%.2f] | EMA200=%.2f",
                          win_str, rng_low, rng_high, (ema_val == EMPTY_VALUE ? 0.0 : ema_val));
   }
};

#endif // __GOLDBOT_STRAT_SESSION_BREAKOUT_MQH__
