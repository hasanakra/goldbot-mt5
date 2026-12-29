//+------------------------------------------------------------------+
//|                                        StrategyMeanReversion.mqh |
//|                 Bollinger Bands(20,2) + RSI(14) + ADX(14) < 28   |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_STRAT_MEAN_REVERSION_MQH__
#define __GOLDBOT_STRAT_MEAN_REVERSION_MQH__

#include "StrategyBase.mqh"

class CStrategyMeanReversion : public CStrategyBase
{
private:
   int m_bb_handle;
   int m_rsi_handle;
   int m_adx_handle;

public:
   CStrategyMeanReversion() : m_bb_handle(INVALID_HANDLE), m_rsi_handle(INVALID_HANDLE), m_adx_handle(INVALID_HANDLE) {}

   virtual bool Init(const SBotConfig &cfg) override
   {
      if(!CStrategyBase::Init(cfg)) return false;
      m_bb_handle  = iBands(m_cfg.symbol, m_cfg.timeframe, m_cfg.mr_bb_period, 0, m_cfg.mr_bb_deviation, PRICE_CLOSE);
      m_rsi_handle = iRSI(m_cfg.symbol, m_cfg.timeframe, m_cfg.mr_rsi_period, PRICE_CLOSE);
      m_adx_handle = iADX(m_cfg.symbol, m_cfg.timeframe, m_cfg.mr_adx_period);
      return (m_bb_handle != INVALID_HANDLE && m_rsi_handle != INVALID_HANDLE && m_adx_handle != INVALID_HANDLE);
   }

   virtual void Deinit() override
   {
      if(m_bb_handle != INVALID_HANDLE)  { IndicatorRelease(m_bb_handle);  m_bb_handle = INVALID_HANDLE; }
      if(m_rsi_handle != INVALID_HANDLE) { IndicatorRelease(m_rsi_handle); m_rsi_handle = INVALID_HANDLE; }
      if(m_adx_handle != INVALID_HANDLE) { IndicatorRelease(m_adx_handle); m_adx_handle = INVALID_HANDLE; }
      CStrategyBase::Deinit();
   }

   virtual string Name() const override { return "Mean Reversion"; }
   virtual string Key() const override  { return "mean_reversion"; }

   virtual bool Evaluate(STradeSignal &sig) override
   {
      sig.Reset();
      double bb_upper = GetBufVal(m_bb_handle, 1, 1);
      double bb_lower = GetBufVal(m_bb_handle, 2, 1);
      double rsi1     = GetBufVal(m_rsi_handle, 0, 1);
      double adx1     = GetBufVal(m_adx_handle, 0, 1);
      double atr_val  = GetBufVal(m_atr_handle, 0, 1);

      if(bb_upper == EMPTY_VALUE || bb_lower == EMPTY_VALUE || rsi1 == EMPTY_VALUE || adx1 == EMPTY_VALUE || atr_val == EMPTY_VALUE || atr_val <= 0.0)
         return false;

      if(adx1 >= m_cfg.mr_adx_max)
         return false;

      double close1 = iClose(m_cfg.symbol, m_cfg.timeframe, 1);
      int    digits = (int)SymbolInfoInteger(m_cfg.symbol, SYMBOL_DIGITS);

      if(close1 < bb_lower && rsi1 <= m_cfg.mr_rsi_oversold)
      {
         sig.direction         = SIGNAL_BUY;
         sig.sl_price          = NormalizeDouble(close1 - atr_val * m_cfg.mr_sl_atr_mult, digits);
         sig.tp_price          = NormalizeDouble(close1 + atr_val * m_cfg.mr_tp_atr_mult, digits);
         sig.trailing_atr_mult = m_cfg.mr_trailing_atr_mult;
         sig.reason            = "BB_Lower+RSI_Oversold";
         return true;
      }

      if(close1 > bb_upper && rsi1 >= m_cfg.mr_rsi_overbought)
      {
         sig.direction         = SIGNAL_SELL;
         sig.sl_price          = NormalizeDouble(close1 + atr_val * m_cfg.mr_sl_atr_mult, digits);
         sig.tp_price          = NormalizeDouble(close1 - atr_val * m_cfg.mr_tp_atr_mult, digits);
         sig.trailing_atr_mult = m_cfg.mr_trailing_atr_mult;
         sig.reason            = "BB_Upper+RSI_Overbought";
         return true;
      }

      return false;
   }

   virtual string Diagnostics() const override
   {
      double bb_upper = GetBufVal(m_bb_handle, 1, 1);
      double bb_lower = GetBufVal(m_bb_handle, 2, 1);
      double rsi1     = GetBufVal(m_rsi_handle, 0, 1);
      double adx1     = GetBufVal(m_adx_handle, 0, 1);
      double close1   = iClose(m_cfg.symbol, m_cfg.timeframe, 1);
      if(bb_upper == EMPTY_VALUE || bb_lower == EMPTY_VALUE || rsi1 == EMPTY_VALUE || adx1 == EMPTY_VALUE)
         return "Waiting for BB/RSI/ADX indicator data";
      return StringFormat("Close=%.2f | BB=[%.2f..%.2f] | RSI=%.1f | ADX=%.1f (max %.0f)",
                          close1, bb_lower, bb_upper, rsi1, adx1, m_cfg.mr_adx_max);
   }
};

#endif // __GOLDBOT_STRAT_MEAN_REVERSION_MQH__
