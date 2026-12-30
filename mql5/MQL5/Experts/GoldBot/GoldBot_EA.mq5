//+------------------------------------------------------------------+
//|                                                   GoldBot_EA.mq5 |
//|              Modular XAUUSD Expert Advisor (3 Strategies)        |
//|              Mirrors Python cloud backtest engine & dashboard    |
//+------------------------------------------------------------------+
#property copyright "GoldBot Project"
#property version   "2.32"
#property description "Modular XAUUSD EA with Instant 5s Hot-Switch, Auto M1/M5 Scalping SL/TP, Breakeven + Trailing Stop & Live Diagnostics"

#include <Trade\Trade.mqh>
#include <GoldBot\Config.mqh>
#include <GoldBot\RiskManager.mqh>
#include <GoldBot\TradeLogger.mqh>
#include <GoldBot\LiveStatusExporter.mqh>
#include <GoldBot\StrategyBase.mqh>
#include <GoldBot\StrategySessionBreakout.mqh>
#include <GoldBot\StrategyTrendPullback.mqh>
#include <GoldBot\StrategyMeanReversion.mqh>

//--- Core Inputs
input ENUM_STRATEGY_MODE InpStrategyMode         = STRAT_SESSION_BREAKOUT; // Active Strategy
input long               InpMagicNumber          = 20261229;               // Magic Number
input int                InpBrokerUtcOffsetHours = 2;                      // Broker Server Time - UTC (hours)

//--- Risk Management Inputs
input double             InpRiskPerTradePct      = 1.0;                    // Risk per trade (%)
input double             InpDailyLossLimitPct    = 50.0;                   // Daily loss limit (%)
input double             InpMaxDrawdownPct       = 50.0;                   // Max drawdown guard (%)
input int                InpMaxSpreadPoints      = 100;                    // Max spread (points, auto x10 on 3-digit)
input int                InpSlippagePoints       = 10;                     // Max deviation/slippage (points)
input bool               InpBlockExtremeVol      = true;                   // Block NewsSpike (ATR ratio >= threshold)
input double             InpExtremeAtrRatio      = 1.8;                    // Extreme ATR ratio threshold
input bool               InpAutoTightM1M5        = true;                   // Auto-tighten SL/TP/Trailing on M1 & M5
input double             InpBreakevenAtrMult     = 0.8;                    // Move SL to Breakeven at +ATR mult
input int                InpBreakevenBufferPts   = 15;                     // Breakeven lock buffer (points)

//--- Session Breakout Parameters
input int                InpSB_AsianStartHour    = 0;                      // Asian Start Hour (UTC)
input int                InpSB_AsianEndHour      = 6;                      // Asian End Hour (UTC)
input int                InpSB_TradeStartHour    = 8;                      // Trade Start Hour (UTC)
input int                InpSB_TradeEndHour      = 12;                     // Trade End Hour (UTC)
input int                InpSB_EmaPeriod         = 200;                    // Trend EMA Period
input double             InpSB_SlAtrMult         = 1.5;                    // SL ATR Multiplier
input double             InpSB_TpAtrMult         = 2.5;                    // TP ATR Multiplier
input double             InpSB_TrailAtrMult      = 1.8;                    // Trailing ATR Multiplier

//--- Trend Pullback Parameters
input int                InpTP_FastEma           = 50;                     // Fast EMA Period
input int                InpTP_SlowEma           = 200;                    // Slow EMA Period
input int                InpTP_RsiPeriod         = 14;                     // RSI Period
input double             InpTP_RsiBuyLevel       = 42.0;                   // RSI Buy Cross Level
input double             InpTP_RsiSellLevel      = 58.0;                   // RSI Sell Cross Level
input double             InpTP_SlAtrMult         = 1.5;                    // SL ATR Multiplier
input double             InpTP_TpAtrMult         = 2.5;                    // TP ATR Multiplier
input double             InpTP_TrailAtrMult      = 1.5;                    // Trailing ATR Multiplier

//--- Mean Reversion Parameters
input int                InpMR_BbPeriod          = 20;                     // Bollinger Period
input double             InpMR_BbDeviation       = 2.0;                    // Bollinger Deviation
input int                InpMR_RsiPeriod         = 14;                     // RSI Period
input double             InpMR_RsiOversold       = 30.0;                   // RSI Oversold Level
input double             InpMR_RsiOverbought     = 70.0;                   // RSI Overbought Level
input int                InpMR_AdxPeriod         = 14;                     // ADX Period
input double             InpMR_AdxMax            = 28.0;                   // Max ADX (Ranging Filter)
input double             InpMR_SlAtrMult         = 1.5;                    // SL ATR Multiplier
input double             InpMR_TpAtrMult         = 2.0;                    // TP ATR Multiplier
input double             InpMR_TrailAtrMult      = 0.0;                    // Trailing ATR Multiplier (0=off)

//--- Globals
CTrade              g_trade;
CRiskManager        g_risk;
CTradeLogger        g_logger;
CLiveStatusExporter g_live;
CStrategyBase *g_strategy = NULL;
SBotConfig     g_cfg;
SLiveDiag      g_diag;
datetime       g_last_bar_time    = 0;
datetime       g_last_export_time = 0;

// Active position telemetry for CSV logging
double         g_active_trail_mult = 0.0;
datetime       g_entry_time        = 0;
double         g_entry_price       = 0.0;
double         g_entry_sl          = 0.0;
double         g_entry_tp          = 0.0;
int            g_entry_hour_utc    = 0;
string         g_entry_session     = "";
double         g_entry_atr_ratio   = 1.0;

ENUM_TIMEFRAMES ParseTimeframeStr(string tf_str)
{
   StringToUpper(tf_str);
   StringTrimLeft(tf_str);
   StringTrimRight(tf_str);
   if(tf_str == "M1")  return PERIOD_M1;
   if(tf_str == "M5")  return PERIOD_M5;
   if(tf_str == "M15") return PERIOD_M15;
   if(tf_str == "M30") return PERIOD_M30;
   if(tf_str == "H1")  return PERIOD_H1;
   if(tf_str == "H4")  return PERIOD_H4;
   if(tf_str == "D1")  return PERIOD_D1;
   return Period();
}

void ConfigureFillingMode()
{
   long filling = SymbolInfoInteger(g_cfg.symbol, SYMBOL_FILLING_MODE);
   if((filling & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
      g_trade.SetTypeFilling(ORDER_FILLING_FOK);
   else if((filling & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
      g_trade.SetTypeFilling(ORDER_FILLING_IOC);
   else
      g_trade.SetTypeFilling(ORDER_FILLING_RETURN);
}

void RefreshAndExportLive(string status_override = "")
{
   g_diag.bid               = SymbolInfoDouble(g_cfg.symbol, SYMBOL_BID);
   g_diag.ask               = SymbolInfoDouble(g_cfg.symbol, SYMBOL_ASK);
   g_diag.digits            = (int)SymbolInfoInteger(g_cfg.symbol, SYMBOL_DIGITS);
   g_diag.spread_points     = SymbolInfoInteger(g_cfg.symbol, SYMBOL_SPREAD);
   g_diag.max_spread_points = g_risk.GetEffectiveMaxSpreadPoints();
   g_diag.bars_count        = Bars(g_cfg.symbol, g_cfg.timeframe);
   g_diag.atr_ratio         = g_risk.GetAtrRatio(1);
   if(status_override != "")
      g_diag.diag_status = status_override;
   g_diag.strategy_diag     = (g_strategy != NULL) ? g_strategy.Diagnostics() : "";

   string strat_key = (g_strategy != NULL) ? g_strategy.Key() : "goldbot";
   g_live.Export(g_cfg, strat_key, g_diag);
   g_last_export_time = TimeGMT();
}

bool InitActiveStrategy()
{
   if(g_strategy != NULL)
   {
      g_strategy.Deinit();
      delete g_strategy;
      g_strategy = NULL;
   }

   switch(g_cfg.strategy_mode)
   {
      case STRAT_SESSION_BREAKOUT:
         g_strategy          = new CStrategySessionBreakout();
         g_active_trail_mult = g_cfg.sb_trailing_atr_mult;
         break;
      case STRAT_TREND_PULLBACK:
         g_strategy          = new CStrategyTrendPullback();
         g_active_trail_mult = g_cfg.tp_trailing_atr_mult;
         break;
      case STRAT_MEAN_REVERSION:
         g_strategy          = new CStrategyMeanReversion();
         g_active_trail_mult = g_cfg.mr_trailing_atr_mult;
         break;
   }

   if(g_strategy == NULL || !g_strategy.Init(g_cfg))
   {
      Print("[GoldBot] Strategy initialization failed");
      return false;
   }
   return true;
}

void SaveRuntimeOverride()
{
   int handle = FileOpen("GoldBot\\runtime_override.txt", FILE_WRITE | FILE_TXT | FILE_COMMON | FILE_ANSI);
   if(handle == INVALID_HANDLE) return;
   FileWriteString(handle, StringFormat("strategy_mode=%d\nrisk_pct=%.2f\ndaily_loss_limit_pct=%.2f\nmax_drawdown_pct=%.2f\n",
      (int)g_cfg.strategy_mode, g_cfg.risk_per_trade_pct, g_cfg.daily_loss_limit_pct, g_cfg.max_drawdown_pct));
   FileClose(handle);
}

void LoadRuntimeOverride(bool &has_loss_override)
{
   has_loss_override = false;
   if(!FileIsExist("GoldBot\\runtime_override.txt", FILE_COMMON)) return;
   int handle = FileOpen("GoldBot\\runtime_override.txt", FILE_READ | FILE_TXT | FILE_COMMON | FILE_ANSI);
   if(handle == INVALID_HANDLE) return;
   while(!FileIsEnding(handle))
   {
      string line = FileReadString(handle);
      int eq = StringFind(line, "=");
      if(eq <= 0) continue;
      string k = StringSubstr(line, 0, eq);
      string v = StringSubstr(line, eq + 1);
      StringTrimLeft(k); StringTrimRight(k);
      StringTrimLeft(v); StringTrimRight(v);
      if(k == "strategy_mode")
      {
         int sm = (int)StringToInteger(v);
         if(sm >= 0 && sm <= 2)
            g_cfg.strategy_mode = (ENUM_STRATEGY_MODE)sm;
      }
      else if(k == "risk_pct")
      {
         double rp = StringToDouble(v);
         if(rp >= 0.1 && rp <= 5.0)
            g_cfg.risk_per_trade_pct = rp;
      }
      else if(k == "daily_loss_limit_pct")
      {
         double dl = StringToDouble(v);
         if(dl >= 1.0 && dl <= 100.0)
         {
            g_cfg.daily_loss_limit_pct = dl;
            has_loss_override = true;
         }
      }
      else if(k == "max_drawdown_pct")
      {
         double dd = StringToDouble(v);
         if(dd >= 1.0 && dd <= 100.0)
         {
            g_cfg.max_drawdown_pct = dd;
            has_loss_override = true;
         }
      }
   }
   FileClose(handle);
}

bool CheckLiveCommand()
{
   string cmd_path = "GoldBot\\live_command.txt";
   if(!FileIsExist(cmd_path, FILE_COMMON)) return false;

   int handle = FileOpen(cmd_path, FILE_READ | FILE_TXT | FILE_COMMON | FILE_ANSI);
   if(handle == INVALID_HANDLE) return false;

   string target_sym = g_cfg.symbol;
   ENUM_TIMEFRAMES target_tf = g_cfg.timeframe;
   int target_sm = (int)g_cfg.strategy_mode;
   double target_risk = g_cfg.risk_per_trade_pct;
   double target_daily_loss = g_cfg.daily_loss_limit_pct;
   double target_max_dd = g_cfg.max_drawdown_pct;

   while(!FileIsEnding(handle))
   {
      string line = FileReadString(handle);
      int eq = StringFind(line, "=");
      if(eq <= 0) continue;
      string k = StringSubstr(line, 0, eq);
      string v = StringSubstr(line, eq + 1);
      StringTrimLeft(k); StringTrimRight(k);
      StringTrimLeft(v); StringTrimRight(v);
      if(k == "symbol" && v != "")                target_sym  = v;
      else if(k == "timeframe" && v != "")        target_tf   = ParseTimeframeStr(v);
      else if(k == "strategy_mode")               target_sm   = (int)StringToInteger(v);
      else if(k == "risk_pct")                    target_risk = StringToDouble(v);
      else if(k == "daily_loss_limit_pct")        target_daily_loss = StringToDouble(v);
      else if(k == "max_drawdown_pct")            target_max_dd = StringToDouble(v);
      else if(k == "max_loss_pct")
      {
         double ml = StringToDouble(v);
         target_daily_loss = ml;
         target_max_dd = ml;
      }
   }
   FileClose(handle);
   FileDelete(cmd_path, FILE_COMMON);

   if(target_sm >= 0 && target_sm <= 2)
      g_cfg.strategy_mode = (ENUM_STRATEGY_MODE)target_sm;
   if(target_risk >= 0.1 && target_risk <= 5.0)
      g_cfg.risk_per_trade_pct = target_risk;
   if(target_daily_loss >= 1.0 && target_daily_loss <= 100.0)
      g_cfg.daily_loss_limit_pct = target_daily_loss;
   if(target_max_dd >= 1.0 && target_max_dd <= 100.0)
      g_cfg.max_drawdown_pct = target_max_dd;
   SaveRuntimeOverride();

   if(target_sym != g_cfg.symbol || target_tf != g_cfg.timeframe)
   {
      SymbolSelect(target_sym, true);
      Print("[GoldBot] Instant hot-switch chart to ", target_sym, " ", EnumToString(target_tf),
            " (strategy_mode=", (int)g_cfg.strategy_mode, " risk=", DoubleToString(g_cfg.risk_per_trade_pct, 2),
            "% DailyLoss=", DoubleToString(g_cfg.daily_loss_limit_pct, 0),
            "% MaxDD=", DoubleToString(g_cfg.max_drawdown_pct, 0), "%)");
      ChartSetSymbolPeriod(0, target_sym, target_tf);
      return true;
   }

   g_risk.Deinit();
   g_risk.Init(g_cfg);
   if(!InitActiveStrategy())
      return true;
   g_last_bar_time = 0;
   Print("[GoldBot] Instant hot-switch applied in-place: ", g_strategy.Name(),
         " on ", g_cfg.symbol, " ", EnumToString(g_cfg.timeframe),
         " (risk=", DoubleToString(g_cfg.risk_per_trade_pct, 2),
         "% DailyLoss=", DoubleToString(g_cfg.daily_loss_limit_pct, 0),
         "% MaxDD=", DoubleToString(g_cfg.max_drawdown_pct, 0), "%)");
   RefreshAndExportLive("Hot-switched to " + g_strategy.Name());
   return true;
}

bool HasOpenPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == g_cfg.symbol &&
         PositionGetInteger(POSITION_MAGIC) == g_cfg.magic_number)
         return true;
   }
   return false;
}

void ProcessMarketCheck()
{
   // Manage trailing stop if a position is open
   if(HasOpenPosition())
   {
      g_risk.ManageTrailingStop(g_trade, g_active_trail_mult);
      return;
   }

   // Evaluate new entries strictly once per closed bar
   datetime bar_time = iTime(g_cfg.symbol, g_cfg.timeframe, 0);
   if(bar_time == 0 || bar_time == g_last_bar_time)
      return;
   g_last_bar_time = bar_time;
   g_diag.bars_evaluated++;

   string block_reason = "";
   if(!g_risk.CanOpenNewTrade(block_reason))
   {
      if(block_reason != "")
      {
         Print("[GoldBot] Entry skipped: ", block_reason);
         RefreshAndExportLive("Blocked: " + block_reason);
      }
      return;
   }

   STradeSignal sig;
   if(!g_strategy.Evaluate(sig))
   {
      RefreshAndExportLive("Monitoring - waiting for signal");
      return;
   }

   double ask    = SymbolInfoDouble(g_cfg.symbol, SYMBOL_ASK);
   double bid    = SymbolInfoDouble(g_cfg.symbol, SYMBOL_BID);
   double point  = SymbolInfoDouble(g_cfg.symbol, SYMBOL_POINT);
   int    digits = (int)SymbolInfoInteger(g_cfg.symbol, SYMBOL_DIGITS);
   if(ask <= 0.0 || bid <= 0.0 || point <= 0.0)
   {
      g_diag.last_order_error = "Invalid market quote (Bid/Ask=0)";
      Print("[GoldBot] ", g_diag.last_order_error);
      RefreshAndExportLive("Error: " + g_diag.last_order_error);
      return;
   }

   double close1 = iClose(g_cfg.symbol, g_cfg.timeframe, 1);
   double sl_dist = MathAbs(close1 - sig.sl_price);
   double tp_dist = MathAbs(sig.tp_price - close1);

   long stops_level  = SymbolInfoInteger(g_cfg.symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freeze_level = SymbolInfoInteger(g_cfg.symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double spread_px  = MathAbs(ask - bid);
   double min_stop   = MathMax((double)(stops_level + freeze_level + 10) * point, spread_px * 1.5 + 5.0 * point);

   if(sl_dist < min_stop) sl_dist = min_stop;
   if(tp_dist < min_stop) tp_dist = min_stop;

   double final_sl = 0.0;
   double final_tp = 0.0;
   if(sig.direction == SIGNAL_BUY)
   {
      final_sl = NormalizeDouble(ask - sl_dist, digits);
      final_tp = NormalizeDouble(ask + tp_dist, digits);
   }
   else if(sig.direction == SIGNAL_SELL)
   {
      final_sl = NormalizeDouble(bid + sl_dist, digits);
      final_tp = NormalizeDouble(bid - tp_dist, digits);
   }

   double lots = g_risk.CalculateLots(sl_dist);
   if(lots <= 0.0)
   {
      g_diag.last_order_error = "Calculated lot size is 0";
      Print("[GoldBot] ", g_diag.last_order_error);
      RefreshAndExportLive("Error: " + g_diag.last_order_error);
      return;
   }

   ConfigureFillingMode();
   bool ok = false;
   if(sig.direction == SIGNAL_BUY)
      ok = g_trade.Buy(lots, g_cfg.symbol, ask, final_sl, final_tp, sig.reason);
   else if(sig.direction == SIGNAL_SELL)
      ok = g_trade.Sell(lots, g_cfg.symbol, bid, final_sl, final_tp, sig.reason);

   if(ok)
   {
      double fill_px          = g_trade.ResultPrice();
      g_active_trail_mult     = sig.trailing_atr_mult;
      g_entry_time            = TimeCurrent();
      g_entry_price           = (fill_px > 0.0) ? fill_px : ((sig.direction == SIGNAL_BUY) ? ask : bid);
      g_entry_sl              = final_sl;
      g_entry_tp              = final_tp;
      g_entry_hour_utc        = g_risk.GetUtcHour(g_entry_time);
      g_entry_session         = g_risk.ClassifySession(g_entry_hour_utc);
      g_entry_atr_ratio       = g_risk.GetAtrRatio(1);
      g_diag.last_order_error = "";
      Print("[GoldBot] Order opened: ", (sig.direction == SIGNAL_BUY ? "BUY" : "SELL"),
            " lots=", DoubleToString(lots, 2), " entry=", DoubleToString(g_entry_price, digits),
            " SL=", DoubleToString(final_sl, digits), " TP=", DoubleToString(final_tp, digits),
            " reason=", sig.reason);
      RefreshAndExportLive("Position open (" + sig.reason + ")");
   }
   else
   {
      g_diag.last_order_error = StringFormat("Retcode %u: %s", g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
      Print("[GoldBot] Order failed: ", g_diag.last_order_error,
            " (SL=", DoubleToString(final_sl, digits), " TP=", DoubleToString(final_tp, digits),
            " Lots=", DoubleToString(lots, 2), ")");
      RefreshAndExportLive("Order failed: " + g_diag.last_order_error);
   }
}

int OnInit()
{
   g_diag.Reset();
   g_cfg.symbol                   = _Symbol;
   g_cfg.timeframe                = Period();
   g_cfg.strategy_mode            = InpStrategyMode;
   g_cfg.magic_number             = InpMagicNumber;
   g_cfg.broker_utc_offset_hours  = InpBrokerUtcOffsetHours;
   g_cfg.risk_per_trade_pct       = InpRiskPerTradePct;
   g_cfg.daily_loss_limit_pct     = InpDailyLossLimitPct;
   g_cfg.max_drawdown_pct         = InpMaxDrawdownPct;
   g_cfg.max_spread_points        = InpMaxSpreadPoints;
   g_cfg.slippage_points          = InpSlippagePoints;
   g_cfg.block_extreme_volatility = InpBlockExtremeVol;
   g_cfg.extreme_atr_ratio        = InpExtremeAtrRatio;

   g_cfg.sb_asian_start_hour      = InpSB_AsianStartHour;
   g_cfg.sb_asian_end_hour        = InpSB_AsianEndHour;
   g_cfg.sb_trade_start_hour      = InpSB_TradeStartHour;
   g_cfg.sb_trade_end_hour        = InpSB_TradeEndHour;
   g_cfg.sb_ema_period            = InpSB_EmaPeriod;
   g_cfg.sb_sl_atr_mult           = InpSB_SlAtrMult;
   g_cfg.sb_tp_atr_mult           = InpSB_TpAtrMult;
   g_cfg.sb_trailing_atr_mult     = InpSB_TrailAtrMult;
   g_cfg.sb_min_range_atr_mult    = 0.8;
   g_cfg.sb_max_range_atr_mult    = 6.0;
   g_cfg.sb_buffer_atr_mult       = 0.1;

   g_cfg.tp_fast_ema              = InpTP_FastEma;
   g_cfg.tp_slow_ema              = InpTP_SlowEma;
   g_cfg.tp_rsi_period            = InpTP_RsiPeriod;
   g_cfg.tp_rsi_buy_level         = InpTP_RsiBuyLevel;
   g_cfg.tp_rsi_sell_level        = InpTP_RsiSellLevel;
   g_cfg.tp_sl_atr_mult           = InpTP_SlAtrMult;
   g_cfg.tp_tp_atr_mult           = InpTP_TpAtrMult;
   g_cfg.tp_trailing_atr_mult     = InpTP_TrailAtrMult;

   g_cfg.mr_bb_period             = InpMR_BbPeriod;
   g_cfg.mr_bb_deviation          = InpMR_BbDeviation;
   g_cfg.mr_rsi_period            = InpMR_RsiPeriod;
   g_cfg.mr_rsi_oversold          = InpMR_RsiOversold;
   g_cfg.mr_rsi_overbought        = InpMR_RsiOverbought;
   g_cfg.mr_adx_period            = InpMR_AdxPeriod;
   g_cfg.mr_adx_max               = InpMR_AdxMax;
   g_cfg.mr_sl_atr_mult           = InpMR_SlAtrMult;
   g_cfg.mr_tp_atr_mult           = InpMR_TpAtrMult;
   g_cfg.mr_trailing_atr_mult     = InpMR_TrailAtrMult;
   g_cfg.breakeven_atr_mult       = InpBreakevenAtrMult;
   g_cfg.breakeven_buffer_pts     = InpBreakevenBufferPts;

   if(InpAutoTightM1M5)
   {
      if(g_cfg.timeframe == PERIOD_M1)
      {
         g_cfg.sb_sl_atr_mult       = 1.0;
         g_cfg.sb_tp_atr_mult       = 1.6;
         g_cfg.sb_trailing_atr_mult = 0.8;
         g_cfg.tp_sl_atr_mult       = 1.0;
         g_cfg.tp_tp_atr_mult       = 1.6;
         g_cfg.tp_trailing_atr_mult = 0.8;
         g_cfg.mr_sl_atr_mult       = 1.0;
         g_cfg.mr_tp_atr_mult       = 1.4;
         g_cfg.mr_trailing_atr_mult = 0.7;
         g_cfg.breakeven_atr_mult   = 0.8;
      }
      else if(g_cfg.timeframe == PERIOD_M5)
      {
         g_cfg.sb_sl_atr_mult       = 1.2;
         g_cfg.sb_tp_atr_mult       = 2.0;
         g_cfg.sb_trailing_atr_mult = 1.0;
         g_cfg.tp_sl_atr_mult       = 1.2;
         g_cfg.tp_tp_atr_mult       = 2.0;
         g_cfg.tp_trailing_atr_mult = 1.0;
         g_cfg.mr_sl_atr_mult       = 1.2;
         g_cfg.mr_tp_atr_mult       = 1.6;
         g_cfg.mr_trailing_atr_mult = 0.9;
         g_cfg.breakeven_atr_mult   = 0.9;
      }
   }

   bool has_loss_override = false;
   LoadRuntimeOverride(has_loss_override);
   // Migrate legacy pre-v2.32 goldbot_params.set that hardcoded InpDailyLossLimitPct=3.00 without InpMaxDrawdownPct
   if(!has_loss_override && MathAbs(InpDailyLossLimitPct - 3.0) < 0.001 && MathAbs(InpMaxDrawdownPct - 50.0) < 0.001)
   {
      g_cfg.daily_loss_limit_pct = 50.0;
      Print("[GoldBot] Migrated legacy 3.0% preset daily limit -> 50.0%");
   }
   g_last_bar_time = 0;

   SymbolSelect(g_cfg.symbol, true);
   g_trade.SetExpertMagicNumber(g_cfg.magic_number);
   g_trade.SetDeviationInPoints(g_cfg.slippage_points);
   ConfigureFillingMode();

   if(!g_risk.Init(g_cfg))
      return INIT_FAILED;

   g_logger.Init();
   EventSetTimer(5);

   if(!InitActiveStrategy())
      return INIT_FAILED;

   RefreshAndExportLive("Waiting for next bar / signal");
   Print("[GoldBot] v2.32 Initialized strategy: ", g_strategy.Name(),
         " on ", g_cfg.symbol, " ", EnumToString(g_cfg.timeframe),
         " | Risk=", DoubleToString(g_cfg.risk_per_trade_pct, 2), "%",
         " DailyLoss=", DoubleToString(g_cfg.daily_loss_limit_pct, 0), "%",
         " MaxDD=", DoubleToString(g_cfg.max_drawdown_pct, 0), "%",
         " | SL=", DoubleToString(g_cfg.tp_sl_atr_mult, 1), "x TP=", DoubleToString(g_cfg.tp_tp_atr_mult, 1),
         "x BE=", DoubleToString(g_cfg.breakeven_atr_mult, 1), "x Trail=", DoubleToString(g_active_trail_mult, 1), "x",
         " | Digits=", g_diag.digits, " Spread=", g_diag.spread_points,
         "/", g_diag.max_spread_points, " Bars=", g_diag.bars_count);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   if(g_strategy != NULL)
   {
      g_strategy.Deinit();
      delete g_strategy;
      g_strategy = NULL;
   }
   g_risk.Deinit();
}

void OnTimer()
{
   if(CheckLiveCommand())
      return;
   ProcessMarketCheck();
   if(TimeGMT() - g_last_export_time >= 10)
      RefreshAndExportLive();
}

void OnTick()
{
   g_diag.ticks_count++;
   ProcessMarketCheck();
}

void OnTradeTransaction(
   const MqlTradeTransaction &trans,
   const MqlTradeRequest     &request,
   const MqlTradeResult      &result
)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   ulong deal_ticket = trans.deal;
   if(deal_ticket == 0) return;
   if(!HistoryDealSelect(deal_ticket)) return;
   if(HistoryDealGetInteger(deal_ticket, DEAL_MAGIC) != g_cfg.magic_number) return;
   if(HistoryDealGetString(deal_ticket, DEAL_SYMBOL) != g_cfg.symbol) return;

   long entry_type = HistoryDealGetInteger(deal_ticket, DEAL_ENTRY);
   if(entry_type != DEAL_ENTRY_OUT && entry_type != DEAL_ENTRY_OUT_BY) return;

   long     deal_type  = HistoryDealGetInteger(deal_ticket, DEAL_TYPE);
   string   direction  = (deal_type == DEAL_TYPE_SELL) ? "BUY" : "SELL"; // Exit deal is opposite of position
   double   exit_price = HistoryDealGetDouble(deal_ticket, DEAL_PRICE);
   double   lots       = HistoryDealGetDouble(deal_ticket, DEAL_VOLUME);
   double   pnl        = HistoryDealGetDouble(deal_ticket, DEAL_PROFIT)
                       + HistoryDealGetDouble(deal_ticket, DEAL_SWAP)
                       + HistoryDealGetDouble(deal_ticket, DEAL_COMMISSION);
   datetime exit_time  = (datetime)HistoryDealGetInteger(deal_ticket, DEAL_TIME);
   long     pos_id     = HistoryDealGetInteger(deal_ticket, DEAL_POSITION_ID);
   string   reason_str = "MT5Close";
   long     reason_code = HistoryDealGetInteger(deal_ticket, DEAL_REASON);
   if(reason_code == DEAL_REASON_TP) reason_str = "TP";
   else if(reason_code == DEAL_REASON_SL) reason_str = "SL";

   double   logged_entry_price = g_entry_price;
   datetime logged_entry_time  = g_entry_time;
   if((logged_entry_price <= 0.0 || logged_entry_time <= 0) && pos_id > 0 && HistorySelectByPosition(pos_id))
   {
      int total_deals = HistoryDealsTotal();
      for(int d = 0; d < total_deals; d++)
      {
         ulong dt = HistoryDealGetTicket(d);
         if(dt > 0 && HistoryDealGetInteger(dt, DEAL_ENTRY) == DEAL_ENTRY_IN)
         {
            if(logged_entry_price <= 0.0)
               logged_entry_price = HistoryDealGetDouble(dt, DEAL_PRICE);
            if(logged_entry_time <= 0)
               logged_entry_time = (datetime)HistoryDealGetInteger(dt, DEAL_TIME);
            break;
         }
      }
   }
   if(logged_entry_price <= 0.0) logged_entry_price = exit_price;
   if(logged_entry_time <= 0)    logged_entry_time  = exit_time;

   int    logged_hour    = (g_entry_time > 0) ? g_entry_hour_utc : g_risk.GetUtcHour(logged_entry_time);
   string logged_session = (g_entry_session != "") ? g_entry_session : g_risk.ClassifySession(logged_hour);

   string strat_key = (g_strategy != NULL) ? g_strategy.Key() : "goldbot";
   RefreshAndExportLive("Last trade closed (" + reason_str + ")");
   g_logger.LogClosedTrade(
      deal_ticket,
      strat_key,
      g_cfg.symbol,
      direction,
      logged_entry_time,
      exit_time,
      logged_entry_price,
      exit_price,
      g_entry_sl,
      g_entry_tp,
      lots,
      pnl,
      reason_str,
      logged_hour,
      logged_session,
      g_entry_atr_ratio
   );

   g_entry_price   = 0.0;
   g_entry_time    = 0;
   g_entry_sl      = 0.0;
   g_entry_tp      = 0.0;
   g_entry_session = "";
}
//+------------------------------------------------------------------+
