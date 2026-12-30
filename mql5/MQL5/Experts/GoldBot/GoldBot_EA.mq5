//+------------------------------------------------------------------+
//|                                                   GoldBot_EA.mq5 |
//|              Modular XAUUSD Expert Advisor (3 Strategies)        |
//|              Multi-Timeframe Parallel Engine (M1 + M5 + M15)     |
//+------------------------------------------------------------------+
#property copyright "GoldBot Project"
#property version   "2.40"
#property description "Modular XAUUSD EA with Parallel Multi-Timeframe Slots (M1/M5/M15), Instant 5s Hot-Switch, Breakeven + Trailing Stop & Live Diagnostics"

#include <Trade\Trade.mqh>
#include <GoldBot\Config.mqh>
#include <GoldBot\RiskManager.mqh>
#include <GoldBot\TradeLogger.mqh>
#include <GoldBot\LiveStatusExporter.mqh>
#include <GoldBot\StrategyBase.mqh>
#include <GoldBot\StrategySessionBreakout.mqh>
#include <GoldBot\StrategyTrendPullback.mqh>
#include <GoldBot\StrategyMeanReversion.mqh>

#define MAX_TF_SLOTS 4

//--- Core Inputs
input ENUM_STRATEGY_MODE InpStrategyMode         = STRAT_SESSION_BREAKOUT; // Active Strategy
input string             InpMultiTimeframes      = "M1,M5,M15";            // Parallel Timeframes (comma-separated, empty = chart TF)
input long               InpMagicNumber          = 20261229;               // Base Magic Number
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
input double             InpMR_RsiOversold       = 30.0;                   // RSI Oversold
input double             InpMR_RsiOverbought     = 70.0;                   // RSI Overbought
input int                InpMR_AdxPeriod         = 14;                     // ADX Period
input double             InpMR_AdxMax            = 25.0;                   // Max ADX for Ranging
input double             InpMR_SlAtrMult         = 1.2;                    // SL ATR Multiplier
input double             InpMR_TpAtrMult         = 1.8;                    // TP ATR Multiplier
input double             InpMR_TrailAtrMult      = 1.0;                    // Trailing ATR Multiplier

//--- Per-Timeframe Independent Bot Slot
class CTfBotSlot
{
public:
   SBotConfig     cfg;
   SLiveDiag      diag;
   CRiskManager   risk;
   CTrade         trade;
   CStrategyBase *strategy;
   string         tf_label;
   datetime       last_bar_time;
   double         active_trail_mult;

   double         entry_price;
   datetime       entry_time;
   double         entry_sl;
   double         entry_tp;
   int            entry_hour_utc;
   string         entry_session;
   double         entry_atr_ratio;

   CTfBotSlot()
      : strategy(NULL), tf_label(""), last_bar_time(0), active_trail_mult(0.0),
        entry_price(0.0), entry_time(0), entry_sl(0.0), entry_tp(0.0),
        entry_hour_utc(0), entry_session(""), entry_atr_ratio(1.0)
   {
      diag.Reset();
   }

   void Deinit()
   {
      if(strategy != NULL)
      {
         strategy.Deinit();
         delete strategy;
         strategy = NULL;
      }
      risk.Deinit();
   }
};

//--- Globals
SBotConfig          g_base_cfg;
string              g_active_tfs_spec = "M1,M5,M15";
CTfBotSlot         *g_slots[MAX_TF_SLOTS];
int                 g_slot_count = 0;
CTradeLogger        g_logger;
CLiveStatusExporter g_live;
datetime            g_last_export_time = 0;
long                g_total_ticks = 0;

//--- Timeframe Helpers
ENUM_TIMEFRAMES ParseTimeframeStr(string tf)
{
   StringToUpper(tf);
   StringTrimLeft(tf);
   StringTrimRight(tf);
   if(tf == "M1")  return PERIOD_M1;
   if(tf == "M5")  return PERIOD_M5;
   if(tf == "M15") return PERIOD_M15;
   if(tf == "M30") return PERIOD_M30;
   if(tf == "H1")  return PERIOD_H1;
   if(tf == "H4")  return PERIOD_H4;
   if(tf == "D1")  return PERIOD_D1;
   return Period();
}

string TimeframeLabel(ENUM_TIMEFRAMES tf)
{
   switch(tf)
   {
      case PERIOD_M1:  return "M1";
      case PERIOD_M5:  return "M5";
      case PERIOD_M15: return "M15";
      case PERIOD_M30: return "M30";
      case PERIOD_H1:  return "H1";
      case PERIOD_H4:  return "H4";
      case PERIOD_D1:  return "D1";
      default:         return EnumToString(tf);
   }
}

long MagicOffsetForTf(ENUM_TIMEFRAMES tf)
{
   switch(tf)
   {
      case PERIOD_M1:  return 1;
      case PERIOD_M5:  return 5;
      case PERIOD_M15: return 15;
      case PERIOD_M30: return 30;
      case PERIOD_H1:  return 60;
      case PERIOD_H4:  return 240;
      case PERIOD_D1:  return 1440;
      default:         return 99;
   }
}

void ConfigureFillingMode(CTrade &trade_obj, string sym)
{
   long filling = SymbolInfoInteger(sym, SYMBOL_FILLING_MODE);
   if((filling & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
      trade_obj.SetTypeFilling(ORDER_FILLING_FOK);
   else if((filling & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
      trade_obj.SetTypeFilling(ORDER_FILLING_IOC);
   else
      trade_obj.SetTypeFilling(ORDER_FILLING_RETURN);
}

int CountOpenPositionsForMagic(string sym, long magic)
{
   int cnt = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == sym &&
         PositionGetInteger(POSITION_MAGIC) == magic)
         cnt++;
   }
   return cnt;
}

bool HasOpenPositionForSlot(const CTfBotSlot *slot)
{
   if(slot == NULL) return false;
   return (CountOpenPositionsForMagic(slot.cfg.symbol, slot.cfg.magic_number) > 0);
}

void BuildSlotConfig(const SBotConfig &base_cfg, ENUM_TIMEFRAMES tf, long magic, SBotConfig &out_cfg)
{
   out_cfg              = base_cfg;
   out_cfg.timeframe    = tf;
   out_cfg.magic_number = magic;

   if(InpAutoTightM1M5)
   {
      if(tf == PERIOD_M1)
      {
         out_cfg.sb_sl_atr_mult       = 1.0;
         out_cfg.sb_tp_atr_mult       = 1.6;
         out_cfg.sb_trailing_atr_mult = 0.8;
         out_cfg.tp_sl_atr_mult       = 1.0;
         out_cfg.tp_tp_atr_mult       = 1.6;
         out_cfg.tp_trailing_atr_mult = 0.8;
         out_cfg.mr_sl_atr_mult       = 1.0;
         out_cfg.mr_tp_atr_mult       = 1.4;
         out_cfg.mr_trailing_atr_mult = 0.7;
         out_cfg.breakeven_atr_mult   = 0.8;
      }
      else if(tf == PERIOD_M5)
      {
         out_cfg.sb_sl_atr_mult       = 1.2;
         out_cfg.sb_tp_atr_mult       = 2.0;
         out_cfg.sb_trailing_atr_mult = 1.0;
         out_cfg.tp_sl_atr_mult       = 1.2;
         out_cfg.tp_tp_atr_mult       = 2.0;
         out_cfg.tp_trailing_atr_mult = 1.0;
         out_cfg.mr_sl_atr_mult       = 1.2;
         out_cfg.mr_tp_atr_mult       = 1.6;
         out_cfg.mr_trailing_atr_mult = 0.9;
         out_cfg.breakeven_atr_mult   = 0.9;
      }
      else
      {
         out_cfg.breakeven_atr_mult   = 1.0;
      }
   }
}

bool InitSlotStrategy(CTfBotSlot *slot)
{
   if(slot == NULL) return false;
   if(slot.strategy != NULL)
   {
      slot.strategy.Deinit();
      delete slot.strategy;
      slot.strategy = NULL;
   }

   switch(slot.cfg.strategy_mode)
   {
      case STRAT_SESSION_BREAKOUT:
         slot.strategy          = new CStrategySessionBreakout();
         slot.active_trail_mult = slot.cfg.sb_trailing_atr_mult;
         break;
      case STRAT_TREND_PULLBACK:
         slot.strategy          = new CStrategyTrendPullback();
         slot.active_trail_mult = slot.cfg.tp_trailing_atr_mult;
         break;
      case STRAT_MEAN_REVERSION:
         slot.strategy          = new CStrategyMeanReversion();
         slot.active_trail_mult = slot.cfg.mr_trailing_atr_mult;
         break;
      default:
         slot.strategy          = new CStrategySessionBreakout();
         slot.active_trail_mult = slot.cfg.sb_trailing_atr_mult;
         break;
   }

   if(!slot.strategy.Init(slot.cfg))
   {
      Print("[GoldBot][", slot.tf_label, "] Strategy initialization failed");
      return false;
   }
   return true;
}

void DeinitAllSlots()
{
   for(int i = 0; i < MAX_TF_SLOTS; i++)
   {
      if(g_slots[i] != NULL)
      {
         g_slots[i].Deinit();
         delete g_slots[i];
         g_slots[i] = NULL;
      }
   }
   g_slot_count = 0;
}

bool InitAllSlots()
{
   DeinitAllSlots();

   ENUM_TIMEFRAMES tfs[MAX_TF_SLOTS];
   int count = 0;

   string spec = g_active_tfs_spec;
   StringTrimLeft(spec);
   StringTrimRight(spec);

   if(spec != "")
   {
      string parts[];
      int n = StringSplit(spec, ',', parts);
      for(int i = 0; i < n && count < MAX_TF_SLOTS; i++)
      {
         string p = parts[i];
         StringTrimLeft(p);
         StringTrimRight(p);
         if(p == "") continue;
         ENUM_TIMEFRAMES parsed = ParseTimeframeStr(p);
         bool dup = false;
         for(int j = 0; j < count; j++)
            if(tfs[j] == parsed) { dup = true; break; }
         if(!dup)
         {
            tfs[count] = parsed;
            count++;
         }
      }
   }

   if(count == 0)
   {
      tfs[0] = g_base_cfg.timeframe;
      count = 1;
   }

   for(int i = 0; i < count; i++)
   {
      CTfBotSlot *slot = new CTfBotSlot();
      ENUM_TIMEFRAMES tf = tfs[i];
      long magic = (count > 1) ? (g_base_cfg.magic_number + MagicOffsetForTf(tf)) : g_base_cfg.magic_number;
      BuildSlotConfig(g_base_cfg, tf, magic, slot.cfg);
      slot.tf_label = TimeframeLabel(tf);
      slot.last_bar_time = 0;

      slot.trade.SetExpertMagicNumber(slot.cfg.magic_number);
      slot.trade.SetDeviationInPoints(slot.cfg.slippage_points);
      ConfigureFillingMode(slot.trade, slot.cfg.symbol);

      if(!slot.risk.Init(slot.cfg) || !InitSlotStrategy(slot))
      {
         slot.Deinit();
         delete slot;
         DeinitAllSlots();
         return false;
      }

      slot.diag.diag_status = "Waiting for next bar / signal";
      g_slots[g_slot_count] = slot;
      g_slot_count++;

      Print("[GoldBot][", slot.tf_label, "] Slot ready: ", slot.strategy.Name(),
            " Magic=", slot.cfg.magic_number,
            " | Risk=", DoubleToString(slot.cfg.risk_per_trade_pct, 2), "%",
            " DailyLoss=", DoubleToString(slot.cfg.daily_loss_limit_pct, 0), "%",
            " MaxDD=", DoubleToString(slot.cfg.max_drawdown_pct, 0), "%",
            " | SL=", DoubleToString(slot.cfg.tp_sl_atr_mult, 1), "x TP=", DoubleToString(slot.cfg.tp_tp_atr_mult, 1),
            "x BE=", DoubleToString(slot.cfg.breakeven_atr_mult, 1), "x Trail=", DoubleToString(slot.active_trail_mult, 1), "x");
   }
   return (g_slot_count > 0);
}

void RefreshAndExportLive(int changed_slot_idx = -1, string status_override = "")
{
   if(g_slot_count <= 0 || g_slots[0] == NULL) return;

   double bid    = SymbolInfoDouble(g_base_cfg.symbol, SYMBOL_BID);
   double ask    = SymbolInfoDouble(g_base_cfg.symbol, SYMBOL_ASK);
   int    digits = (int)SymbolInfoInteger(g_base_cfg.symbol, SYMBOL_DIGITS);
   long   spread = SymbolInfoInteger(g_base_cfg.symbol, SYMBOL_SPREAD);

   STfSlotStatus slot_statuses[];
   ArrayResize(slot_statuses, g_slot_count);

   string tf_joined = "";
   for(int i = 0; i < g_slot_count; i++)
   {
      CTfBotSlot *slot = g_slots[i];
      slot.diag.bid               = bid;
      slot.diag.ask               = ask;
      slot.diag.digits            = digits;
      slot.diag.spread_points     = spread;
      slot.diag.max_spread_points = slot.risk.GetEffectiveMaxSpreadPoints();
      slot.diag.bars_count        = Bars(slot.cfg.symbol, slot.cfg.timeframe);
      slot.diag.ticks_count       = g_total_ticks;
      slot.diag.atr_ratio         = slot.risk.GetAtrRatio(1);
      if(i == changed_slot_idx && status_override != "")
         slot.diag.diag_status = status_override;
      slot.diag.strategy_diag     = (slot.strategy != NULL) ? slot.strategy.Diagnostics() : "";

      string base_key = (slot.strategy != NULL) ? slot.strategy.Key() : "goldbot";
      string tf_lower = slot.tf_label;
      StringToLower(tf_lower);

      slot_statuses[i].timeframe_label  = slot.tf_label;
      slot_statuses[i].magic_number     = slot.cfg.magic_number;
      slot_statuses[i].strategy_key     = base_key + "_" + tf_lower;
      slot_statuses[i].bars_count       = slot.diag.bars_count;
      slot_statuses[i].bars_evaluated   = slot.diag.bars_evaluated;
      slot_statuses[i].atr_ratio        = slot.diag.atr_ratio;
      slot_statuses[i].status           = slot.diag.diag_status;
      slot_statuses[i].strategy_diag    = slot.diag.strategy_diag;
      slot_statuses[i].last_order_error = slot.diag.last_order_error;
      slot_statuses[i].open_count       = CountOpenPositionsForMagic(slot.cfg.symbol, slot.cfg.magic_number);

      if(i > 0) tf_joined += "+";
      tf_joined += slot.tf_label;
   }

   CTfBotSlot *primary = g_slots[0];
   string strat_key = (primary.strategy != NULL) ? primary.strategy.Key() : "goldbot";
   string tf_disp   = (g_slot_count > 1) ? tf_joined : EnumToString(primary.cfg.timeframe);

   g_live.Export(primary.cfg, strat_key, primary.diag, slot_statuses, g_slot_count, tf_disp);
   g_last_export_time = TimeGMT();
}

void SaveRuntimeOverride()
{
   int handle = FileOpen("GoldBot\\runtime_override.txt", FILE_WRITE | FILE_TXT | FILE_COMMON | FILE_ANSI);
   if(handle == INVALID_HANDLE) return;
   FileWriteString(handle, StringFormat("strategy_mode=%d\nrisk_pct=%.2f\ndaily_loss_limit_pct=%.2f\nmax_drawdown_pct=%.2f\ntimeframes=%s\n",
      (int)g_base_cfg.strategy_mode, g_base_cfg.risk_per_trade_pct, g_base_cfg.daily_loss_limit_pct, g_base_cfg.max_drawdown_pct, g_active_tfs_spec));
   FileClose(handle);
}

void LoadRuntimeOverride(bool &has_loss_override, bool &has_tfs_override)
{
   has_loss_override = false;
   has_tfs_override  = false;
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
            g_base_cfg.strategy_mode = (ENUM_STRATEGY_MODE)sm;
      }
      else if(k == "risk_pct")
      {
         double rp = StringToDouble(v);
         if(rp >= 0.1 && rp <= 5.0)
            g_base_cfg.risk_per_trade_pct = rp;
      }
      else if(k == "daily_loss_limit_pct")
      {
         double dl = StringToDouble(v);
         if(dl >= 1.0 && dl <= 100.0)
         {
            g_base_cfg.daily_loss_limit_pct = dl;
            has_loss_override = true;
         }
      }
      else if(k == "max_drawdown_pct")
      {
         double dd = StringToDouble(v);
         if(dd >= 1.0 && dd <= 100.0)
         {
            g_base_cfg.max_drawdown_pct = dd;
            has_loss_override = true;
         }
      }
      else if(k == "timeframes")
      {
         g_active_tfs_spec = v;
         has_tfs_override  = true;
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

   string target_sym         = g_base_cfg.symbol;
   ENUM_TIMEFRAMES target_tf = g_base_cfg.timeframe;
   int target_sm             = (int)g_base_cfg.strategy_mode;
   double target_risk        = g_base_cfg.risk_per_trade_pct;
   double target_daily_loss  = g_base_cfg.daily_loss_limit_pct;
   double target_max_dd      = g_base_cfg.max_drawdown_pct;
   string target_tfs         = g_active_tfs_spec;
   bool has_tfs_key          = false;
   bool has_single_tf        = false;

   while(!FileIsEnding(handle))
   {
      string line = FileReadString(handle);
      int eq = StringFind(line, "=");
      if(eq <= 0) continue;
      string k = StringSubstr(line, 0, eq);
      string v = StringSubstr(line, eq + 1);
      StringTrimLeft(k); StringTrimRight(k);
      StringTrimLeft(v); StringTrimRight(v);
      if(k == "symbol" && v != "")                target_sym = v;
      else if(k == "timeframe" && v != "")        { target_tf = ParseTimeframeStr(v); has_single_tf = true; }
      else if(k == "timeframes")                  { target_tfs = v; has_tfs_key = true; }
      else if(k == "strategy_mode")               target_sm = (int)StringToInteger(v);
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
      g_base_cfg.strategy_mode = (ENUM_STRATEGY_MODE)target_sm;
   if(target_risk >= 0.1 && target_risk <= 5.0)
      g_base_cfg.risk_per_trade_pct = target_risk;
   if(target_daily_loss >= 1.0 && target_daily_loss <= 100.0)
      g_base_cfg.daily_loss_limit_pct = target_daily_loss;
   if(target_max_dd >= 1.0 && target_max_dd <= 100.0)
      g_base_cfg.max_drawdown_pct = target_max_dd;

   if(has_tfs_key)
      g_active_tfs_spec = target_tfs;
   else if(has_single_tf)
      g_active_tfs_spec = "";

   SaveRuntimeOverride();

   if(target_sym != g_base_cfg.symbol || (g_active_tfs_spec == "" && target_tf != g_base_cfg.timeframe))
   {
      SymbolSelect(target_sym, true);
      Print("[GoldBot] Instant hot-switch chart to ", target_sym, " ", EnumToString(target_tf),
            " (tfs='", g_active_tfs_spec, "' strategy_mode=", (int)g_base_cfg.strategy_mode,
            " risk=", DoubleToString(g_base_cfg.risk_per_trade_pct, 2),
            "% DailyLoss=", DoubleToString(g_base_cfg.daily_loss_limit_pct, 0), "%)");
      ChartSetSymbolPeriod(0, target_sym, target_tf);
      return true;
   }

   if(!InitAllSlots())
      return true;

   Print("[GoldBot] Instant hot-switch applied in-place: slots=", g_slot_count,
         " tfs='", g_active_tfs_spec, "' strategy_mode=", (int)g_base_cfg.strategy_mode,
         " risk=", DoubleToString(g_base_cfg.risk_per_trade_pct, 2),
         "% DailyLoss=", DoubleToString(g_base_cfg.daily_loss_limit_pct, 0), "%");
   RefreshAndExportLive(0, "Hot-switched live");
   return true;
}

void ProcessSlot(int idx)
{
   if(idx < 0 || idx >= g_slot_count || g_slots[idx] == NULL) return;
   CTfBotSlot *slot = g_slots[idx];

   // Manage trailing stop & breakeven for this slot's open position
   if(HasOpenPositionForSlot(slot))
   {
      slot.risk.ManageTrailingStop(slot.trade, slot.active_trail_mult);
      return;
   }

   // Evaluate new entries strictly once per closed bar of this slot's timeframe
   datetime bar_time = iTime(slot.cfg.symbol, slot.cfg.timeframe, 0);
   if(bar_time == 0 || bar_time == slot.last_bar_time)
      return;
   slot.last_bar_time = bar_time;
   slot.diag.bars_evaluated++;

   string block_reason = "";
   if(!slot.risk.CanOpenNewTrade(block_reason))
   {
      if(block_reason != "")
      {
         Print("[GoldBot][", slot.tf_label, "] Entry skipped: ", block_reason);
         RefreshAndExportLive(idx, "Blocked: " + block_reason);
      }
      return;
   }

   STradeSignal sig;
   if(!slot.strategy.Evaluate(sig))
   {
      RefreshAndExportLive(idx, "Monitoring - waiting for signal");
      return;
   }

   double ask    = SymbolInfoDouble(slot.cfg.symbol, SYMBOL_ASK);
   double bid    = SymbolInfoDouble(slot.cfg.symbol, SYMBOL_BID);
   double point  = SymbolInfoDouble(slot.cfg.symbol, SYMBOL_POINT);
   int    digits = (int)SymbolInfoInteger(slot.cfg.symbol, SYMBOL_DIGITS);
   if(ask <= 0.0 || bid <= 0.0 || point <= 0.0)
   {
      slot.diag.last_order_error = "Invalid market quote (Bid/Ask=0)";
      Print("[GoldBot][", slot.tf_label, "] ", slot.diag.last_order_error);
      RefreshAndExportLive(idx, "Error: " + slot.diag.last_order_error);
      return;
   }

   double close1  = iClose(slot.cfg.symbol, slot.cfg.timeframe, 1);
   double sl_dist = MathAbs(close1 - sig.sl_price);
   double tp_dist = MathAbs(sig.tp_price - close1);

   long stops_level  = SymbolInfoInteger(slot.cfg.symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freeze_level = SymbolInfoInteger(slot.cfg.symbol, SYMBOL_TRADE_FREEZE_LEVEL);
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

   double lots = slot.risk.CalculateLots(sl_dist);
   if(lots <= 0.0)
   {
      slot.diag.last_order_error = "Calculated lot size is 0";
      Print("[GoldBot][", slot.tf_label, "] ", slot.diag.last_order_error);
      RefreshAndExportLive(idx, "Error: " + slot.diag.last_order_error);
      return;
   }

   ConfigureFillingMode(slot.trade, slot.cfg.symbol);
   string order_comment = "[" + slot.tf_label + "] " + sig.reason;
   bool ok = false;
   if(sig.direction == SIGNAL_BUY)
      ok = slot.trade.Buy(lots, slot.cfg.symbol, ask, final_sl, final_tp, order_comment);
   else if(sig.direction == SIGNAL_SELL)
      ok = slot.trade.Sell(lots, slot.cfg.symbol, bid, final_sl, final_tp, order_comment);

   if(ok)
   {
      double fill_px             = slot.trade.ResultPrice();
      slot.active_trail_mult     = sig.trailing_atr_mult;
      slot.entry_time            = TimeCurrent();
      slot.entry_price           = (fill_px > 0.0) ? fill_px : ((sig.direction == SIGNAL_BUY) ? ask : bid);
      slot.entry_sl              = final_sl;
      slot.entry_tp              = final_tp;
      slot.entry_hour_utc        = slot.risk.GetUtcHour(slot.entry_time);
      slot.entry_session         = slot.risk.ClassifySession(slot.entry_hour_utc);
      slot.entry_atr_ratio       = slot.risk.GetAtrRatio(1);
      slot.diag.last_order_error = "";
      Print("[GoldBot][", slot.tf_label, "] Order opened: ", (sig.direction == SIGNAL_BUY ? "BUY" : "SELL"),
            " lots=", DoubleToString(lots, 2), " entry=", DoubleToString(slot.entry_price, digits),
            " SL=", DoubleToString(final_sl, digits), " TP=", DoubleToString(final_tp, digits),
            " reason=", sig.reason);
      RefreshAndExportLive(idx, "Position open (" + sig.reason + ")");
   }
   else
   {
      slot.diag.last_order_error = StringFormat("Retcode %u: %s", slot.trade.ResultRetcode(), slot.trade.ResultRetcodeDescription());
      Print("[GoldBot][", slot.tf_label, "] Order failed: ", slot.diag.last_order_error,
            " (Ask=", DoubleToString(ask, digits), " Bid=", DoubleToString(bid, digits),
            " SL=", DoubleToString(final_sl, digits), " TP=", DoubleToString(final_tp, digits),
            " Lots=", DoubleToString(lots, 2), ")");
      RefreshAndExportLive(idx, "Order failed: " + slot.diag.last_order_error);
   }
}

void ProcessAllSlots()
{
   for(int i = 0; i < g_slot_count; i++)
      ProcessSlot(i);
}

int OnInit()
{
   for(int i = 0; i < MAX_TF_SLOTS; i++)
      g_slots[i] = NULL;
   g_slot_count = 0;
   g_total_ticks = 0;

   g_base_cfg.symbol                   = _Symbol;
   g_base_cfg.timeframe                = Period();
   g_base_cfg.strategy_mode            = InpStrategyMode;
   g_base_cfg.magic_number             = InpMagicNumber;
   g_base_cfg.broker_utc_offset_hours  = InpBrokerUtcOffsetHours;
   g_base_cfg.risk_per_trade_pct       = InpRiskPerTradePct;
   g_base_cfg.daily_loss_limit_pct     = InpDailyLossLimitPct;
   g_base_cfg.max_drawdown_pct         = InpMaxDrawdownPct;
   g_base_cfg.max_spread_points        = InpMaxSpreadPoints;
   g_base_cfg.slippage_points          = InpSlippagePoints;
   g_base_cfg.block_extreme_volatility = InpBlockExtremeVol;
   g_base_cfg.extreme_atr_ratio        = InpExtremeAtrRatio;

   g_base_cfg.sb_asian_start_hour      = InpSB_AsianStartHour;
   g_base_cfg.sb_asian_end_hour        = InpSB_AsianEndHour;
   g_base_cfg.sb_trade_start_hour      = InpSB_TradeStartHour;
   g_base_cfg.sb_trade_end_hour        = InpSB_TradeEndHour;
   g_base_cfg.sb_ema_period            = InpSB_EmaPeriod;
   g_base_cfg.sb_sl_atr_mult           = InpSB_SlAtrMult;
   g_base_cfg.sb_tp_atr_mult           = InpSB_TpAtrMult;
   g_base_cfg.sb_trailing_atr_mult     = InpSB_TrailAtrMult;
   g_base_cfg.sb_min_range_atr_mult    = 0.8;
   g_base_cfg.sb_max_range_atr_mult    = 6.0;
   g_base_cfg.sb_buffer_atr_mult       = 0.1;

   g_base_cfg.tp_fast_ema              = InpTP_FastEma;
   g_base_cfg.tp_slow_ema              = InpTP_SlowEma;
   g_base_cfg.tp_rsi_period            = InpTP_RsiPeriod;
   g_base_cfg.tp_rsi_buy_level         = InpTP_RsiBuyLevel;
   g_base_cfg.tp_rsi_sell_level        = InpTP_RsiSellLevel;
   g_base_cfg.tp_sl_atr_mult           = InpTP_SlAtrMult;
   g_base_cfg.tp_tp_atr_mult           = InpTP_TpAtrMult;
   g_base_cfg.tp_trailing_atr_mult     = InpTP_TrailAtrMult;

   g_base_cfg.mr_bb_period             = InpMR_BbPeriod;
   g_base_cfg.mr_bb_deviation          = InpMR_BbDeviation;
   g_base_cfg.mr_rsi_period            = InpMR_RsiPeriod;
   g_base_cfg.mr_rsi_oversold          = InpMR_RsiOversold;
   g_base_cfg.mr_rsi_overbought        = InpMR_RsiOverbought;
   g_base_cfg.mr_adx_period            = InpMR_AdxPeriod;
   g_base_cfg.mr_adx_max               = InpMR_AdxMax;
   g_base_cfg.mr_sl_atr_mult           = InpMR_SlAtrMult;
   g_base_cfg.mr_tp_atr_mult           = InpMR_TpAtrMult;
   g_base_cfg.mr_trailing_atr_mult     = InpMR_TrailAtrMult;
   g_base_cfg.breakeven_atr_mult       = InpBreakevenAtrMult;
   g_base_cfg.breakeven_buffer_pts     = InpBreakevenBufferPts;

   g_active_tfs_spec = InpMultiTimeframes;

   bool has_loss_override = false;
   bool has_tfs_override  = false;
   LoadRuntimeOverride(has_loss_override, has_tfs_override);

   // Migrate legacy pre-v2.32 goldbot_params.set that hardcoded InpDailyLossLimitPct=3.00 without InpMaxDrawdownPct
   if(!has_loss_override && MathAbs(InpDailyLossLimitPct - 3.0) < 0.001 && MathAbs(InpMaxDrawdownPct - 50.0) < 0.001)
   {
      g_base_cfg.daily_loss_limit_pct = 50.0;
      Print("[GoldBot] Migrated legacy 3.0% preset daily limit -> 50.0%");
   }

   SymbolSelect(g_base_cfg.symbol, true);
   g_logger.Init();
   EventSetTimer(5);

   if(!InitAllSlots())
      return INIT_FAILED;

   RefreshAndExportLive();
   Print("[GoldBot] v2.40 Multi-TF Engine initialized on ", g_base_cfg.symbol,
         " | Active slots: ", g_slot_count, " (", g_active_tfs_spec, ")",
         " | Risk=", DoubleToString(g_base_cfg.risk_per_trade_pct, 2), "%",
         " DailyLoss=", DoubleToString(g_base_cfg.daily_loss_limit_pct, 0), "%",
         " MaxDD=", DoubleToString(g_base_cfg.max_drawdown_pct, 0), "%");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   DeinitAllSlots();
}

void OnTimer()
{
   if(CheckLiveCommand())
      return;
   ProcessAllSlots();
   if(TimeGMT() - g_last_export_time >= 10)
      RefreshAndExportLive();
}

void OnTick()
{
   g_total_ticks++;
   ProcessAllSlots();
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

   long deal_magic = HistoryDealGetInteger(deal_ticket, DEAL_MAGIC);
   int slot_idx = -1;
   for(int i = 0; i < g_slot_count; i++)
   {
      if(g_slots[i] != NULL && g_slots[i].cfg.magic_number == deal_magic)
      {
         slot_idx = i;
         break;
      }
   }
   if(slot_idx < 0) return;

   long entry_type = HistoryDealGetInteger(deal_ticket, DEAL_ENTRY);
   if(entry_type != DEAL_ENTRY_OUT && entry_type != DEAL_ENTRY_OUT_BY) return;

   CTfBotSlot *slot = g_slots[slot_idx];
   double   exit_price = HistoryDealGetDouble(deal_ticket, DEAL_PRICE);
   double   lots       = HistoryDealGetDouble(deal_ticket, DEAL_VOLUME);
   double   pnl        = HistoryDealGetDouble(deal_ticket, DEAL_PROFIT)
                       + HistoryDealGetDouble(deal_ticket, DEAL_SWAP)
                       + HistoryDealGetDouble(deal_ticket, DEAL_COMMISSION);
   long     deal_type  = HistoryDealGetInteger(deal_ticket, DEAL_TYPE);
   long     reason     = HistoryDealGetInteger(deal_ticket, DEAL_REASON);
   datetime exit_time  = (datetime)HistoryDealGetInteger(deal_ticket, DEAL_TIME);
   long     pos_id     = HistoryDealGetInteger(deal_ticket, DEAL_POSITION_ID);

   string direction = (deal_type == DEAL_TYPE_SELL) ? "BUY" : "SELL";
   string reason_str = "Closed";
   if(reason == DEAL_REASON_TP)      reason_str = "TP";
   else if(reason == DEAL_REASON_SL) reason_str = "SL";

   double   logged_entry_price = slot.entry_price;
   datetime logged_entry_time  = slot.entry_time;
   if(logged_entry_price <= 0.0 && pos_id > 0 && HistorySelectByPosition(pos_id))
   {
      int deals_total = HistoryDealsTotal();
      for(int k = 0; k < deals_total; k++)
      {
         ulong dtkt = HistoryDealGetTicket(k);
         if(dtkt == 0) continue;
         if(HistoryDealGetInteger(dtkt, DEAL_ENTRY) == DEAL_ENTRY_IN)
         {
            logged_entry_price = HistoryDealGetDouble(dtkt, DEAL_PRICE);
            logged_entry_time  = (datetime)HistoryDealGetInteger(dtkt, DEAL_TIME);
            break;
         }
      }
   }
   if(logged_entry_price <= 0.0) logged_entry_price = exit_price;
   if(logged_entry_time <= 0)    logged_entry_time  = exit_time;

   int    logged_hour    = (slot.entry_time > 0) ? slot.entry_hour_utc : slot.risk.GetUtcHour(logged_entry_time);
   string logged_session = (slot.entry_session != "") ? slot.entry_session : slot.risk.ClassifySession(logged_hour);

   string base_key = (slot.strategy != NULL) ? slot.strategy.Key() : "goldbot";
   string tf_lower = slot.tf_label;
   StringToLower(tf_lower);
   string strat_key = base_key + "_" + tf_lower;

   RefreshAndExportLive(slot_idx, "Last trade closed (" + reason_str + ")");
   g_logger.LogClosedTrade(
      deal_ticket,
      strat_key,
      slot.cfg.symbol,
      direction,
      logged_entry_time,
      exit_time,
      logged_entry_price,
      exit_price,
      slot.entry_sl,
      slot.entry_tp,
      lots,
      pnl,
      reason_str,
      logged_hour,
      logged_session,
      slot.entry_atr_ratio
   );

   slot.entry_price   = 0.0;
   slot.entry_time    = 0;
   slot.entry_sl      = 0.0;
   slot.entry_tp      = 0.0;
   slot.entry_session = "";
}
//+------------------------------------------------------------------+
