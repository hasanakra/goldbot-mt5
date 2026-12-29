//+------------------------------------------------------------------+
//|                                                 StrategyBase.mqh |
//|                        Abstract Base Class for Modular Strategies|
//+------------------------------------------------------------------+
#ifndef __GOLDBOT_STRATEGYBASE_MQH__
#define __GOLDBOT_STRATEGYBASE_MQH__

#include "Config.mqh"

class CStrategyBase
{
protected:
   SBotConfig m_cfg;
   int        m_atr_handle;

   double GetBufVal(int handle, int buffer_idx, int shift) const
   {
      if(handle == INVALID_HANDLE) return EMPTY_VALUE;
      double buf[];
      ArraySetAsSeries(buf, true);
      if(CopyBuffer(handle, buffer_idx, shift, 1, buf) != 1) return EMPTY_VALUE;
      return buf[0];
   }

   int GetUtcHour(datetime server_time) const
   {
      MqlDateTime dt;
      TimeToStruct(server_time - m_cfg.broker_utc_offset_hours * 3600, dt);
      return dt.hour;
   }

   datetime GetUtcDate(datetime server_time) const
   {
      MqlDateTime dt;
      TimeToStruct(server_time - m_cfg.broker_utc_offset_hours * 3600, dt);
      dt.hour = 0; dt.min = 0; dt.sec = 0;
      return StructToTime(dt);
   }

public:
   CStrategyBase() : m_atr_handle(INVALID_HANDLE) {}
   virtual ~CStrategyBase() { Deinit(); }

   virtual bool Init(const SBotConfig &cfg)
   {
      m_cfg = cfg;
      m_atr_handle = iATR(m_cfg.symbol, m_cfg.timeframe, 14);
      return (m_atr_handle != INVALID_HANDLE);
   }

   virtual void Deinit()
   {
      if(m_atr_handle != INVALID_HANDLE)
      {
         IndicatorRelease(m_atr_handle);
         m_atr_handle = INVALID_HANDLE;
      }
   }

   virtual bool   Evaluate(STradeSignal &sig) = 0;
   virtual string Name() const = 0;
   virtual string Key() const  = 0;
   virtual string Diagnostics() const { return ""; }
};

#endif // __GOLDBOT_STRATEGYBASE_MQH__
