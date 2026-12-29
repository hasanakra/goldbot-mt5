//+------------------------------------------------------------------+
//|                                        StrategyTrendPullback.mqh |
//|                      EMA(50/200) Trend + RSI(14) Pullback        |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_STRAT_TREND_PULLBACK_MQH__
#define __GOLDBOT_STRAT_TREND_PULLBACK_MQH__

#include "StrategyBase.mqh"

class CStrategyTrendPullback : public CStrategyBase
{
private:
   int m_fast_ema_handle;
   int m_slow_ema_handle;
   int m_rsi_handle;

public:
   CStrategyTrendPullback() : m_fast_ema_handle(INVALID_HANDLE), m_slow_ema_handle(INVALID_HANDLE), m_rsi_handle(INVALID_HANDLE) {}

   virtual bool Init(const SBotConfig &cfg) override
   {
      if(!CStrategyBase::Init(cfg)) return false;
      m_fast_ema_handle = iMA(m_cfg.symbol, m_cfg.timeframe, m_cfg.tp_fast_ema, 0, MODE_EMA, PRICE_CLOSE);
      m_slow_ema_handle = iMA(m_cfg.symbol, m_cfg.timeframe, m_cfg.tp_slow_ema, 0, MODE_EMA, PRICE_CLOSE);
      m_rsi_handle      = iRSI(m_cfg.symbol, m_cfg.timeframe, m_cfg.tp_rsi_period, PRICE_CLOSE);
      return (m_fast_ema_handle != INVALID_HANDLE && m_slow_ema_handle != INVALID_HANDLE && m_rsi_handle != INVALID_HANDLE);
   }

   virtual void Deinit() override
   {
      if(m_fast_ema_handle != INVALID_HANDLE) { IndicatorRelease(m_fast_ema_handle); m_fast_ema_handle = INVALID_HANDLE; }
      if(m_slow_ema_handle != INVALID_HANDLE) { IndicatorRelease(m_slow_ema_handle); m_slow_ema_handle = INVALID_HANDLE; }
      if(m_rsi_handle != INVALID_HANDLE)      { IndicatorRelease(m_rsi_handle);      m_rsi_handle = INVALID_HANDLE; }
      CStrategyBase::Deinit();
   }

   virtual string Name() const override { return "Trend Pullback"; }
   virtual string Key() const override  { return "trend_pullback"; }

   virtual bool Evaluate(STradeSignal &sig) override
   {
      sig.Reset();
      double fast_ema = GetBufVal(m_fast_ema_handle, 0, 1);
      double slow_ema = GetBufVal(m_slow_ema_handle, 0, 1);
      double rsi1     = GetBufVal(m_rsi_handle, 0, 1);
      double rsi2     = GetBufVal(m_rsi_handle, 0, 2);
      double atr_val  = GetBufVal(m_atr_handle, 0, 1);

      if(fast_ema == EMPTY_VALUE || slow_ema == EMPTY_VALUE || rsi1 == EMPTY_VALUE || rsi2 == EMPTY_VALUE || atr_val == EMPTY_VALUE || atr_val <= 0.0)
         return false;

      double close1 = iClose(m_cfg.symbol, m_cfg.timeframe, 1);
      double close2 = iClose(m_cfg.symbol, m_cfg.timeframe, 2);
      int    digits = (int)SymbolInfoInteger(m_cfg.symbol, SYMBOL_DIGITS);

      if(fast_ema > slow_ema && rsi2 <= m_cfg.tp_rsi_buy_level && rsi1 > m_cfg.tp_rsi_buy_level && close1 > close2)
      {
         sig.direction         = SIGNAL_BUY;
         sig.sl_price          = NormalizeDouble(close1 - atr_val * m_cfg.tp_sl_atr_mult, digits);
         sig.tp_price          = NormalizeDouble(close1 + atr_val * m_cfg.tp_tp_atr_mult, digits);
         sig.trailing_atr_mult = m_cfg.tp_trailing_atr_mult;
         sig.reason            = "Uptrend+RSIPullback";
         return true;
      }

      if(fast_ema < slow_ema && rsi2 >= m_cfg.tp_rsi_sell_level && rsi1 < m_cfg.tp_rsi_sell_level && close1 < close2)
      {
         sig.direction         = SIGNAL_SELL;
         sig.sl_price          = NormalizeDouble(close1 + atr_val * m_cfg.tp_sl_atr_mult, digits);
         sig.tp_price          = NormalizeDouble(close1 - atr_val * m_cfg.tp_tp_atr_mult, digits);
         sig.trailing_atr_mult = m_cfg.tp_trailing_atr_mult;
         sig.reason            = "Downtrend+RSIPullback";
         return true;
      }

      return false;
   }

   virtual string Diagnostics() const override
   {
      double fast_ema = GetBufVal(m_fast_ema_handle, 0, 1);
      double slow_ema = GetBufVal(m_slow_ema_handle, 0, 1);
      double rsi1     = GetBufVal(m_rsi_handle, 0, 1);
      double rsi2     = GetBufVal(m_rsi_handle, 0, 2);
      double atr_val  = GetBufVal(m_atr_handle, 0, 1);
      if(fast_ema == EMPTY_VALUE || slow_ema == EMPTY_VALUE || rsi1 == EMPTY_VALUE || atr_val == EMPTY_VALUE)
         return "Waiting for EMA50/200/RSI indicator data";
      string trend = (fast_ema > slow_ema) ? "UP" : "DOWN";
      string need  = (fast_ema > slow_ema)
                     ? StringFormat("BUY needs RSI<=%.0f->%.0f", m_cfg.tp_rsi_buy_level, m_cfg.tp_rsi_buy_level)
                     : StringFormat("SELL needs RSI>=%.0f->%.0f", m_cfg.tp_rsi_sell_level, m_cfg.tp_rsi_sell_level);
      return StringFormat("Trend=%s | EMA50=%.2f EMA200=%.2f | RSI=%.1f (prev %.1f) | ATR=%.2f | %s",
                          trend, fast_ema, slow_ema, rsi1, (rsi2 == EMPTY_VALUE ? 0.0 : rsi2), atr_val, need);
   }
};

#endif // __GOLDBOT_STRAT_TREND_PULLBACK_MQH__
