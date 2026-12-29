//+------------------------------------------------------------------+
//|                                                  TradeLogger.mqh |
//|                        CSV Telemetry Logger for Dashboard Sync   |
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_TRADELOGGER_MQH__
#define __GOLDBOT_TRADELOGGER_MQH__

class CTradeLogger
{
private:
   string m_file_path;

public:
   CTradeLogger() : m_file_path("GoldBot\\trades_log.csv") {}

   void Init(string custom_path = "")
   {
      if(custom_path != "")
         m_file_path = custom_path;

      if(!FileIsExist(m_file_path, FILE_COMMON))
      {
         int handle = FileOpen(m_file_path, FILE_WRITE | FILE_CSV | FILE_COMMON | FILE_ANSI, ',');
         if(handle != INVALID_HANDLE)
         {
            FileWrite(handle,
               "ticket", "strategy", "symbol", "direction",
               "entry_time", "exit_time", "entry_price", "exit_price",
               "sl", "tp", "lots", "pnl", "exit_reason",
               "hour_utc", "session", "atr_ratio"
            );
            FileClose(handle);
         }
      }
   }

   void LogClosedTrade(
      ulong    ticket,
      string   strategy,
      string   symbol,
      string   direction,
      datetime entry_time,
      datetime exit_time,
      double   entry_price,
      double   exit_price,
      double   sl,
      double   tp,
      double   lots,
      double   pnl,
      string   exit_reason,
      int      hour_utc,
      string   session,
      double   atr_ratio
   )
   {
      int handle = FileOpen(m_file_path, FILE_READ | FILE_WRITE | FILE_CSV | FILE_COMMON | FILE_ANSI, ',');
      if(handle == INVALID_HANDLE)
      {
         Print("[TradeLogger] Could not open ", m_file_path, " err=", GetLastError());
         return;
      }
      FileSeek(handle, 0, SEEK_END);
      FileWrite(handle,
         (string)ticket,
         strategy,
         symbol,
         direction,
         TimeToString(entry_time, TIME_DATE | TIME_MINUTES),
         TimeToString(exit_time, TIME_DATE | TIME_MINUTES),
         DoubleToString(entry_price, 2),
         DoubleToString(exit_price, 2),
         DoubleToString(sl, 2),
         DoubleToString(tp, 2),
         DoubleToString(lots, 2),
         DoubleToString(pnl, 2),
         exit_reason,
         (string)hour_utc,
         session,
         DoubleToString(atr_ratio, 2)
      );
      FileClose(handle);
   }
};

#endif // __GOLDBOT_TRADELOGGER_MQH__
