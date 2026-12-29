# دليل التشغيل أونلاين بالكامل (GitHub + VPS) بتكلفة إضافية $0

هذا المشروع مصمم ليعمل **أونلاين بالكامل** بدون استهلاك جهازك الشخصي، باستخدام الـ **VPS** الموجود لديك أصلاً + **GitHub Actions & GitHub Pages** المجانيين.

---

## 1) تفعيل المختبر السحابي ولوحة التحكم أونلاين (مجاني)
1. أنشئ مستودعاً (Repository) على حسابك في **GitHub** وارفع ملفات هذا المشروع إليه على فرع `main`.
2. من إعدادات المستودع: **Settings → Pages → Source** اختر **GitHub Actions**.
3. ادخل إلى تبويب **Actions** وشغّل **Backtest & Publish Dashboard**:
   - يمكنك تعديل `risk_pct` و `daily_loss_limit` و `block_news_spikes` و `timeframe` مباشرة من المتصفح.
   - يقوم GitHub تلقائياً بجلب بيانات الذهب (`GC=F`) أونلاين، اختبار الاستراتيجيات الثلاث، ونشر **لوحة التحكم التفاعلية** على رابط مجاني دائم.

---

## 2) تشغيل الإكسبرت `GoldBot_EA` على الـ VPS (حساب ديمو أولاً)
1. انسخ المشروع إلى الـ VPS (أو نزّله من GitHub).
2. شغّل سكربت التثبيت والترجمة داخل PowerShell على الـ VPS:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\vps\deploy_to_mt5.ps1
   ```
   سيقوم السكربت بنسخ الملفات إلى مجلد بيانات MT5 وترجمة `GoldBot_EA.mq5` عبر `metaeditor64.exe`.
3. في MetaTrader 5 على الـ VPS:
   - اضغط **Refresh** على Navigator ثم **Expert Advisors → GoldBot → GoldBot_EA**.
   - افتح شارت **XAUUSD** على فريم **M15** واسحب الإكسبرت إليه.
   - فعّل **Algo Trading**.
   - اضبط `InpStrategyMode` لاختبار إحدى الاستراتيجيات الثلاث (ابدأ بـ **حساب ديمو** دائماً).
   - تأكد من ضبط `InpBrokerUtcOffsetHours` (الفرق بالساعات بين وقت سيرفر البروكر وUTC؛ غالباً `2` شتاءً و`3` صيفاً).

---

## 3) استيراد نتائج MT5 الحقيقية إلى لوحة التحكم
الإكسبرت يسجّل كل صفقة مغلقة تلقائياً في:
`%APPDATA%\MetaQuotes\Terminal\Common\Files\GoldBot\trades_log.csv`

لتحديث لوحة التحكم بنتائجك الحقيقية على MT5:
```powershell
powershell -ExecutionPolicy Bypass -File .\vps\sync_mt5_logs.ps1 -InitialBalance 10000
```
ثم ارفع `dashboard/data/results.json` و `dashboard/data/results.js` أو راجع النتائج مباشرة من `dashboard/index.html`.
