//+------------------------------------------------------------------+
//|                                           LiveStatusExporter.mqh |
//|           Exports Live Account Info & Open Positions as JSON     |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_LIVESTATUSEXPORTER_MQH__
#define __GOLDBOT_LIVESTATUSEXPORTER_MQH__

#include "Config.mqh"

class CLiveStatusExporter
{
private:
   string m_file_path;

   string JsonEscape(string s) const
   {
      StringReplace(s, "\\", "\\\\");
      StringReplace(s, "\"", "\\\"");
      StringReplace(s, "\r", " ");
      StringReplace(s, "\n", " ");
      return s;
   }

public:
   CLiveStatusExporter() : m_file_path("GoldBot\\live_status.json") {}

   void Export(const SBotConfig &cfg, string strategy_key, const SLiveDiag &diag)
   {
      string   server       = AccountInfoString(ACCOUNT_SERVER);
      long     login        = AccountInfoInteger(ACCOUNT_LOGIN);
      long     mode_enum    = AccountInfoInteger(ACCOUNT_TRADE_MODE);
      string   mode_str     = (mode_enum == ACCOUNT_TRADE_MODE_DEMO) ? "DEMO" :
                              (mode_enum == ACCOUNT_TRADE_MODE_CONTEST) ? "CONTEST" : "REAL";
      string   currency     = AccountInfoString(ACCOUNT_CURRENCY);
      long     leverage     = AccountInfoInteger(ACCOUNT_LEVERAGE);
      double   balance      = AccountInfoDouble(ACCOUNT_BALANCE);
      double   equity       = AccountInfoDouble(ACCOUNT_EQUITY);
      double   margin       = AccountInfoDouble(ACCOUNT_MARGIN);
      double   free_margin  = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      double   floating_pnl = AccountInfoDouble(ACCOUNT_PROFIT);
      bool     algo_ok      = ((bool)TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) &&
                               (bool)MQLInfoInteger(MQL_TRADE_ALLOWED));
      datetime now_gmt      = TimeGMT();
      string   updated_str  = TimeToString(now_gmt, TIME_DATE | TIME_MINUTES | TIME_SECONDS) + " UTC";

      string pos_json = "[";
      int added = 0;
      int total = PositionsTotal();
      for(int i = total - 1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;

         string   p_sym     = PositionGetString(POSITION_SYMBOL);
         long     p_magic   = PositionGetInteger(POSITION_MAGIC);
         long     p_type    = PositionGetInteger(POSITION_TYPE);
         string   p_dir     = (p_type == POSITION_TYPE_BUY) ? "BUY" : "SELL";
         double   p_lots    = PositionGetDouble(POSITION_VOLUME);
         double   p_open    = PositionGetDouble(POSITION_PRICE_OPEN);
         double   p_cur     = PositionGetDouble(POSITION_PRICE_CURRENT);
         double   p_sl      = PositionGetDouble(POSITION_SL);
         double   p_tp      = PositionGetDouble(POSITION_TP);
         double   p_profit  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         datetime p_time    = (datetime)PositionGetInteger(POSITION_TIME);
         string   p_comment = PositionGetString(POSITION_COMMENT);
         bool     is_bot    = (p_magic == cfg.magic_number);

         if(added > 0) pos_json += ",";
         pos_json += StringFormat(
            "{\"ticket\":%I64u,\"symbol\":\"%s\",\"direction\":\"%s\",\"lots\":%.2f,"
            "\"open_price\":%.2f,\"current_price\":%.2f,\"sl\":%.2f,\"tp\":%.2f,"
            "\"profit\":%.2f,\"open_time\":\"%s\",\"comment\":\"%s\",\"is_bot\":%s}",
            ticket,
            JsonEscape(p_sym),
            p_dir,
            p_lots,
            p_open,
            p_cur,
            p_sl,
            p_tp,
            p_profit,
            TimeToString(p_time, TIME_DATE | TIME_MINUTES),
            JsonEscape(p_comment),
            is_bot ? "true" : "false"
         );
         added++;
      }
      pos_json += "]";

      string diag_json = StringFormat(
         "{\"bid\":%.3f,\"ask\":%.3f,\"digits\":%d,\"spread_points\":%I64d,"
         "\"max_spread_points\":%I64d,\"bars_count\":%d,\"ticks_count\":%I64d,"
         "\"bars_evaluated\":%I64d,\"atr_ratio\":%.2f,\"status\":\"%s\","
         "\"strategy_diag\":\"%s\",\"last_order_error\":\"%s\"}",
         diag.bid,
         diag.ask,
         diag.digits,
         diag.spread_points,
         diag.max_spread_points,
         diag.bars_count,
         diag.ticks_count,
         diag.bars_evaluated,
         diag.atr_ratio,
         JsonEscape(diag.diag_status),
         JsonEscape(diag.strategy_diag),
         JsonEscape(diag.last_order_error)
      );

      string json = StringFormat(
         "{\n"
         "  \"connected\": true,\n"
         "  \"ea_version\": \"2.32\",\n"
         "  \"updated_at_utc\": \"%s\",\n"
         "  \"broker_server\": \"%s\",\n"
         "  \"account_login\": %I64d,\n"
         "  \"account_mode\": \"%s\",\n"
         "  \"currency\": \"%s\",\n"
         "  \"leverage\": %I64d,\n"
         "  \"balance\": %.2f,\n"
         "  \"equity\": %.2f,\n"
         "  \"margin\": %.2f,\n"
         "  \"free_margin\": %.2f,\n"
         "  \"floating_pnl\": %.2f,\n"
         "  \"algo_trading_enabled\": %s,\n"
         "  \"symbol\": \"%s\",\n"
         "  \"timeframe\": \"%s\",\n"
         "  \"strategy\": \"%s\",\n"
         "  \"risk_per_trade_pct\": %.2f,\n"
         "  \"daily_loss_limit_pct\": %.2f,\n"
         "  \"max_drawdown_pct\": %.2f,\n"
         "  \"diagnostics\": %s,\n"
         "  \"open_positions\": %s\n"
         "}\n",
         updated_str,
         JsonEscape(server),
         login,
         mode_str,
         JsonEscape(currency),
         leverage,
         balance,
         equity,
         margin,
         free_margin,
         floating_pnl,
         algo_ok ? "true" : "false",
         JsonEscape(cfg.symbol),
         EnumToString(cfg.timeframe),
         JsonEscape(strategy_key),
         cfg.risk_per_trade_pct,
         cfg.daily_loss_limit_pct,
         cfg.max_drawdown_pct,
         diag_json,
         pos_json
      );

      int handle = FileOpen(m_file_path, FILE_WRITE | FILE_TXT | FILE_COMMON | FILE_ANSI);
      if(handle == INVALID_HANDLE)
      {
         Print("[LiveStatusExporter] Failed to write ", m_file_path, " err=", GetLastError());
         return;
      }
      FileWriteString(handle, json);
      FileClose(handle);
   }
};

#endif // __GOLDBOT_LIVESTATUSEXPORTER_MQH__
