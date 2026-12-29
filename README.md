# GoldBot MT5 — مشروع بوت تداول الذهب الآلي ولوحة التحليل

مشروع **Modular** متكامل لتداول الذهب (`XAUUSD`) على **MetaTrader 5** مع مختبر اختبار سحابي ولوحة تحكم تحليلية عربية تفاعلية تعمل أونلاين بالكامل.

## هيكل المشروع
- `config/settings.json`: الإعدادات المركزية (المخاطرة، حد الخسارة اليومي، حظر الأخبار، ومعلمات الاستراتيجيات).
- `engine/`: محرك الاختبار والتحليل بـ Python 3.12 (بدون مكتبات إجبارية للتشغيل المحلي):
  - `indicators.py`: مؤشرات EMA / SMA / RSI / ATR / Bollinger Bands / ADX.
  - `data_loader.py`: قراءة بيانات MT5 CSV، جلب بيانات الذهب أونلاين (`GC=F`)، وتوليد بيانات اختبارية.
  - `strategies.py`: الاستراتيجيات الثلاث (`SessionBreakout`, `TrendPullback`, `MeanReversion`).
  - `backtester.py`: محاكي الصفقات وإدارة المخاطر وتسجيل الساعة والجلسة والتذبذب لكل صفقة.
  - `analytics.py`: حساب مؤشرات الأداء + تشخيص الأخطاء التلقائي بالعربية.
  - `mt5_report_importer.py`: استيراد سجل صفقات MT5 الحقيقي إلى لوحة التحكم.
- `mql5/MQL5/`: إكسبرت MetaTrader 5 أصلي ومقسّم إلى وحدات نظيفة:
  - `Experts/GoldBot/GoldBot_EA.mq5`
  - `Include/GoldBot/` (`Config.mqh`, `RiskManager.mqh`, `TradeLogger.mqh`, والاستراتيجيات الثلاث).
- `dashboard/`: لوحة تحكم ويب تفاعلية عربية (تعمل محلياً عبر `index.html` وأونلاين مجاناً على **GitHub Pages**).
- `.github/workflows/backtest-and-publish.yml`: تشغيل الاختبارات أونلاين ونشر لوحة التحكم تلقائياً.
- `vps/`: سكربتات التثبيت والمزامنة على الـ Windows VPS + دليل [`VPS_SETUP_AR.md`](vps/VPS_SETUP_AR.md).

## الاستراتيجيات الثلاث
1. **Session Breakout**: كسر رينج الجلسة الآسيوية (00:00–06:59 UTC) خلال لندن والتداخل مع فلتر `EMA200` ووقف `ATR`.
2. **Trend Pullback**: تتبع الاتجاه (`EMA50/200`) والدخول بعد ارتداد `RSI(14)` مع وقف متحرك `ATR`.
3. **Mean Reversion**: ارتداد سعري على حدود `Bollinger Bands(20,2)` و`RSI(14)` بشرط سوق عرضي (`ADX < 28`).
