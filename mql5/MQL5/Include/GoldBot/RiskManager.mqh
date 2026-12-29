//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|                        GoldBot Risk & Volatility Guards          |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_RISKMANAGER_MQH__
#define __GOLDBOT_RISKMANAGER_MQH__

#include <Trade\Trade.mqh>
#include "Config.mqh"

class CRiskManager
{
private:
   SBotConfig m_cfg;
   int        m_atr_handle;
   datetime   m_current_day;
   double     m_daily_start_balance;
   double     m_peak_equity;

   datetime GetUtcTime(datetime server_time) const
   {
      return server_time - m_cfg.broker_utc_offset_hours * 3600;
   }

public:
   CRiskManager() : m_atr_handle(INVALID_HANDLE), m_current_day(0), m_daily_start_balance(0.0), m_peak_equity(0.0) {}

   bool Init(const SBotConfig &cfg)
   {
      m_cfg = cfg;
      m_atr_handle = iATR(m_cfg.symbol, m_cfg.timeframe, 14);
      if(m_atr_handle == INVALID_HANDLE)
      {
         Print("[RiskManager] Failed to create ATR handle");
         return false;
      }
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
      m_daily_start_balance = bal;
      m_peak_equity         = MathMax(bal, eq);
      m_current_day         = 0;
      return true;
   }

   void Deinit()
   {
      if(m_atr_handle != INVALID_HANDLE)
      {
         IndicatorRelease(m_atr_handle);
         m_atr_handle = INVALID_HANDLE;
      }
   }

   int GetUtcHour(datetime server_time) const
   {
      MqlDateTime dt;
      TimeToStruct(GetUtcTime(server_time), dt);
      return dt.hour;
   }

   string ClassifySession(int hour_utc) const
   {
      if(hour_utc >= 0 && hour_utc <= 6)   return "Asian";
      if(hour_utc >= 7 && hour_utc <= 11)  return "London";
      if(hour_utc >= 12 && hour_utc <= 16) return "Overlap";
      if(hour_utc >= 17 && hour_utc <= 20) return "NewYork";
      return "Rollover";
   }

   double GetCurrentAtr(int shift = 1) const
   {
      if(m_atr_handle == INVALID_HANDLE) return 0.0;
      double buf[];
      ArraySetAsSeries(buf, true);
      if(CopyBuffer(m_atr_handle, 0, shift, 1, buf) != 1) return 0.0;
      return buf[0];
   }

   double GetAtrRatio(int shift = 1) const
   {
      if(m_atr_handle == INVALID_HANDLE) return 1.0;
      double buf[];
      ArraySetAsSeries(buf, true);
      if(CopyBuffer(m_atr_handle, 0, shift, 20, buf) != 20) return 1.0;
      double sum = 0.0;
      for(int i = 0; i < 20; i++) sum += buf[i];
      double avg = sum / 20.0;
      if(avg <= 0.0) return 1.0;
      return buf[0] / avg;
   }

   void UpdateEquityTracking()
   {
      MqlDateTime dt;
      TimeToStruct(GetUtcTime(TimeCurrent()), dt);
      dt.hour = 0; dt.min = 0; dt.sec = 0;
      datetime today = StructToTime(dt);

      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);

      if(today != m_current_day)
      {
         m_current_day = today;
         m_daily_start_balance = bal;
      }
      if(eq > m_peak_equity)
         m_peak_equity = eq;
   }

   long GetEffectiveMaxSpreadPoints() const
   {
      if(m_cfg.max_spread_points <= 0) return 0;
      int digits = (int)SymbolInfoInteger(m_cfg.symbol, SYMBOL_DIGITS);
      if(digits >= 3 && m_cfg.max_spread_points <= 200)
         return (long)m_cfg.max_spread_points * 10;
      return (long)m_cfg.max_spread_points;
   }

   bool CanOpenNewTrade(string &block_reason)
   {
      UpdateEquityTracking();
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);

      // 0. Symbol trading availability check
      long trade_mode = SymbolInfoInteger(m_cfg.symbol, SYMBOL_TRADE_MODE);
      if(trade_mode == SYMBOL_TRADE_MODE_DISABLED || trade_mode == SYMBOL_TRADE_MODE_CLOSEONLY)
      {
         block_reason = StringFormat("Symbol %s trading disabled (mode=%I64d)", m_cfg.symbol, trade_mode);
         return false;
      }

      // 1. Max overall drawdown guard
      if(m_cfg.max_drawdown_pct > 0.0 && m_peak_equity > 0.0)
      {
         double dd_pct = (m_peak_equity - eq) / m_peak_equity * 100.0;
         if(dd_pct >= m_cfg.max_drawdown_pct)
         {
            block_reason = StringFormat("MaxDD %.2f%% reached", dd_pct);
            return false;
         }
      }

      // 2. Daily loss limit guard
      if(m_cfg.daily_loss_limit_pct > 0.0 && m_daily_start_balance > 0.0)
      {
         double daily_loss = (m_daily_start_balance - eq) / m_daily_start_balance * 100.0;
         if(daily_loss >= m_cfg.daily_loss_limit_pct)
         {
            block_reason = StringFormat("DailyLoss %.2f%% reached", daily_loss);
            return false;
         }
      }

      // 3. Spread filter (auto-scales for 3-digit Gold brokers)
      long spread_pts = SymbolInfoInteger(m_cfg.symbol, SYMBOL_SPREAD);
      long max_spread = GetEffectiveMaxSpreadPoints();
      if(max_spread > 0 && spread_pts > max_spread)
      {
         block_reason = StringFormat("Spread %I64d > %I64d", spread_pts, max_spread);
         return false;
      }

      // 4. Extreme volatility / News-spike guard
      if(m_cfg.block_extreme_volatility)
      {
         double ratio = GetAtrRatio(1);
         if(ratio >= m_cfg.extreme_atr_ratio)
         {
            block_reason = StringFormat("NewsSpike ATR ratio %.2f", ratio);
            return false;
         }
      }

      block_reason = "";
      return true;
   }

   double CalculateLots(double sl_distance_price) const
   {
      if(sl_distance_price <= 0.0) return 0.0;

      double equity     = AccountInfoDouble(ACCOUNT_EQUITY);
      double risk_usd   = equity * (m_cfg.risk_per_trade_pct / 100.0);
      double tick_size  = SymbolInfoDouble(m_cfg.symbol, SYMBOL_TRADE_TICK_SIZE);
      double tick_value = SymbolInfoDouble(m_cfg.symbol, SYMBOL_TRADE_TICK_VALUE);
      double min_lot    = SymbolInfoDouble(m_cfg.symbol, SYMBOL_VOLUME_MIN);
      double max_lot    = SymbolInfoDouble(m_cfg.symbol, SYMBOL_VOLUME_MAX);
      double lot_step   = SymbolInfoDouble(m_cfg.symbol, SYMBOL_VOLUME_STEP);

      if(tick_size <= 0.0 || tick_value <= 0.0 || lot_step <= 0.0)
         return min_lot;

      double loss_per_lot = (sl_distance_price / tick_size) * tick_value;
      if(loss_per_lot <= 0.0) return min_lot;

      double raw_lots = risk_usd / loss_per_lot;
      double stepped  = MathFloor(raw_lots / lot_step) * lot_step;
      stepped = MathMax(min_lot, MathMin(max_lot, stepped));
      return NormalizeDouble(stepped, 2);
   }

   void ManageTrailingStop(CTrade &trade, double trailing_atr_mult)
   {
      if(trailing_atr_mult <= 0.0 && m_cfg.breakeven_atr_mult <= 0.0) return;
      double atr_val = GetCurrentAtr(1);
      if(atr_val <= 0.0) return;

      int    digits      = (int)SymbolInfoInteger(m_cfg.symbol, SYMBOL_DIGITS);
      double point       = SymbolInfoDouble(m_cfg.symbol, SYMBOL_POINT);
      double bid         = SymbolInfoDouble(m_cfg.symbol, SYMBOL_BID);
      double ask         = SymbolInfoDouble(m_cfg.symbol, SYMBOL_ASK);
      double stops_level = (double)SymbolInfoInteger(m_cfg.symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
      double min_step    = 5.0 * point;
      double be_buf      = MathMax((double)m_cfg.breakeven_buffer_pts * point, MathAbs(ask - bid));

      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_cfg.symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_cfg.magic_number) continue;

         long   type       = PositionGetInteger(POSITION_TYPE);
         double open_price = PositionGetDouble(POSITION_PRICE_OPEN);
         double cur_sl     = PositionGetDouble(POSITION_SL);
         double cur_tp     = PositionGetDouble(POSITION_TP);
         double target_sl  = 0.0;

         if(type == POSITION_TYPE_BUY)
         {
            double profit_dist = bid - open_price;
            // 1. Breakeven lock-in (entry + spread buffer)
            if(m_cfg.breakeven_atr_mult > 0.0 && profit_dist >= atr_val * m_cfg.breakeven_atr_mult)
            {
               double be_sl = NormalizeDouble(open_price + be_buf, digits);
               if(be_sl < bid - stops_level && (cur_sl == 0.0 || be_sl > cur_sl + min_step))
                  target_sl = be_sl;
            }
            // 2. Trailing stop behind price
            if(trailing_atr_mult > 0.0)
            {
               double tr_sl = NormalizeDouble(bid - atr_val * trailing_atr_mult, digits);
               if(tr_sl > open_price && tr_sl < bid - stops_level && (cur_sl == 0.0 || tr_sl > cur_sl + min_step))
                  if(tr_sl > target_sl) target_sl = tr_sl;
            }
            if(target_sl > 0.0 && (cur_sl == 0.0 || target_sl > cur_sl + min_step))
               trade.PositionModify(ticket, target_sl, cur_tp);
         }
         else if(type == POSITION_TYPE_SELL)
         {
            double profit_dist = open_price - ask;
            // 1. Breakeven lock-in (entry - spread buffer)
            if(m_cfg.breakeven_atr_mult > 0.0 && profit_dist >= atr_val * m_cfg.breakeven_atr_mult)
            {
               double be_sl = NormalizeDouble(open_price - be_buf, digits);
               if(be_sl > ask + stops_level && (cur_sl == 0.0 || be_sl < cur_sl - min_step))
                  target_sl = be_sl;
            }
            // 2. Trailing stop behind price
            if(trailing_atr_mult > 0.0)
            {
               double tr_sl = NormalizeDouble(ask + atr_val * trailing_atr_mult, digits);
               if(tr_sl < open_price && tr_sl > ask + stops_level && (cur_sl == 0.0 || tr_sl < cur_sl - min_step))
                  if(target_sl == 0.0 || tr_sl < target_sl) target_sl = tr_sl;
            }
            if(target_sl > 0.0 && (cur_sl == 0.0 || target_sl < cur_sl - min_step))
               trade.PositionModify(ticket, target_sl, cur_tp);
         }
      }
   }
};

#endif // __GOLDBOT_RISKMANAGER_MQH__
