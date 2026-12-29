# دليل تشغيل GoldBot MT5 على Linux VPS مجاناً ($0) عبر Docker + Wine + noVNC

هذا الخيار يشغّل **MetaTrader 5** وبوت التداول الآلي **`GoldBot_EA.mq5`** 24/7 على نفس الـ Linux VPS الموجود لديك **بدون أي تكلفة إضافية**.

---

## 1) أمر واحد فقط لتشغيل كل شيء على الـ Linux VPS
اتصل بالـ VPS عبر SSH ثم نفّذ هذا الأمر الواحد:

```bash
git clone https://github.com/hasanakra/goldbot-mt5.git ~/goldbot-mt5 && cd ~/goldbot-mt5 && bash vps/linux/setup_linux_vps.sh
```

> إذا لم يكن `git` مثبتاً على الـ VPS، نفّذ قبله: `sudo apt update && sudo apt install -y git`

ماذا يفعل السكربت تلقائياً؟
- يفحص الـ RAM ويُنشئ **2GB Swap** تلقائياً إذا كانت الذاكرة أقل من 3GB.
- يثبّت **Docker** و **Docker Compose** إذا لم يكونا موجودين.
- يولّد كلمة مرور قوية لحساب واجهة MT5 ويحفظها في `vps/linux/.env`.
- يشغّل حاوية `goldbot-mt5` (`gmag11/metatrader5_vnc`) تلقائياً 24/7 (`restart: unless-stopped`).
- ينسخ ملفات الإكسبرت `GoldBot_EA.mq5` إلى داخل MT5 بمجرد جاهزية مجلد `MQL5`.

---

## 2) فتح شاشة MetaTrader 5 من متصفحك (آمن عبر SSH Tunnel)
من كمبيوترك، افتح الطرفية (PowerShell أو Terminal) ونفّذ:

```bash
ssh -L 3000:localhost:3000 root@YOUR_VPS_IP
```

ثم افتح في المتصفح: **http://localhost:3000**

أدخل اسم المستخدم (`goldbot`) وكلمة المرور التي ظهرت لك في نهاية تشغيل السكربت.

---

## 3) تفعيل التداول الآلي (حساب ديمو أولاً)
1. سجّل دخولك إلى **حساب Demo** في MetaTrader 5.
2. إذا لم يكن الإكسبرت ظاهراً بعد أول تشغيل لـ MT5، نفّذ على الـ VPS:
   ```bash
   bash ~/goldbot-mt5/vps/linux/deploy_ea_linux.sh
   ```
3. اضغط **Refresh** على Navigator → **Expert Advisors → GoldBot → GoldBot_EA**.
4. افتح شارت **`XAUUSD`** على فريم **`M15`** واسحب **`GoldBot_EA`** إليه وفعّل **`Algo Trading`**.
5. اضبط الإعدادات:
   - `InpStrategyMode` = **`STRAT_SESSION_BREAKOUT`**
   - `InpRiskPerTradePct` = **`1.0`**
   - `InpDailyLossLimitPct` = **`3.0`**
   - `InpBrokerUtcOffsetHours` = فرق وقت سيرفر البروكر عن UTC (غالباً **`2`** شتاءً و **`3`** صيفاً).
   - `InpMaxSpreadPoints` = **`40`** (رقمين عشريين) أو **`400`** (ثلاثة أرقام عشرية).

---

## 4) مزامنة صفقات MT5 الحقيقية مع لوحة التحكم
```bash
bash ~/goldbot-mt5/vps/linux/sync_logs_linux.sh 10000 XAUUSD M15
```
