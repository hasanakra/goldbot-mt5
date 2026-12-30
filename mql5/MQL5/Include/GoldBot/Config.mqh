//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|                        GoldBot Modular MT5 Expert Advisor        |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_CONFIG_MQH__
#define __GOLDBOT_CONFIG_MQH__

enum ENUM_STRATEGY_MODE
{
   STRAT_SESSION_BREAKOUT = 0, // Session Breakout (Asian -> London/NY)
   STRAT_TREND_PULLBACK   = 1, // Trend Pullback (EMA50/200 + RSI)
   STRAT_MEAN_REVERSION   = 2  // Mean Reversion (BB + RSI + ADX)
};

enum ENUM_SIGNAL_DIR
{
   SIGNAL_NONE = 0,
   SIGNAL_BUY  = 1,
   SIGNAL_SELL = -1
};

struct STradeSignal
{
   ENUM_SIGNAL_DIR direction;
   double          sl_price;
   double          tp_price;
   double          trailing_atr_mult;
   string          reason;

   void Reset()
   {
      direction         = SIGNAL_NONE;
      sl_price          = 0.0;
      tp_price          = 0.0;
      trailing_atr_mult = 0.0;
      reason            = "";
   }
};

struct SBotConfig
{
   string             symbol;
   ENUM_TIMEFRAMES    timeframe;
   ENUM_STRATEGY_MODE strategy_mode;
   long               magic_number;
   int                broker_utc_offset_hours;

   double             risk_per_trade_pct;
   double             daily_loss_limit_pct;
   double             max_drawdown_pct;
   int                max_spread_points;
   int                slippage_points;
   bool               block_extreme_volatility;
   double             extreme_atr_ratio;
   double             breakeven_atr_mult;
   int                breakeven_buffer_pts;

   // Session Breakout
   int                sb_asian_start_hour;
   int                sb_asian_end_hour;
   int                sb_trade_start_hour;
   int                sb_trade_end_hour;
   int                sb_ema_period;
   double             sb_sl_atr_mult;
   double             sb_tp_atr_mult;
   double             sb_trailing_atr_mult;
   double             sb_min_range_atr_mult;
   double             sb_max_range_atr_mult;
   double             sb_buffer_atr_mult;

   // Trend Pullback
   int                tp_fast_ema;
   int                tp_slow_ema;
   int                tp_rsi_period;
   double             tp_rsi_buy_level;
   double             tp_rsi_sell_level;
   double             tp_sl_atr_mult;
   double             tp_tp_atr_mult;
   double             tp_trailing_atr_mult;

   // Mean Reversion
   int                mr_bb_period;
   double             mr_bb_deviation;
   int                mr_rsi_period;
   double             mr_rsi_oversold;
   double             mr_rsi_overbought;
   int                mr_adx_period;
   double             mr_adx_max;
   double             mr_sl_atr_mult;
   double             mr_tp_atr_mult;
   double             mr_trailing_atr_mult;
};

struct SLiveDiag
{
   double bid;
   double ask;
   int    digits;
   long   spread_points;
   long   max_spread_points;
   int    bars_count;
   long   ticks_count;
   long   bars_evaluated;
   double atr_ratio;
   string diag_status;
   string strategy_diag;
   string last_order_error;

   void Reset()
   {
      bid               = 0.0;
      ask               = 0.0;
      digits            = 2;
      spread_points     = 0;
      max_spread_points = 0;
      bars_count        = 0;
      ticks_count       = 0;
      bars_evaluated    = 0;
      atr_ratio         = 1.0;
      diag_status       = "Initializing";
      strategy_diag     = "";
      last_order_error  = "";
   }
};

struct STfSlotStatus
{
   string timeframe_label;
   long   magic_number;
   string strategy_key;
   int    bars_count;
   long   bars_evaluated;
   double atr_ratio;
   string status;
   string strategy_diag;
   string last_order_error;
   int    open_count;
};

#endif // __GOLDBOT_CONFIG_MQH__
