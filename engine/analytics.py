"""Deep performance analytics & automated Arabic error-diagnosis generator."""

from __future__ import annotations

import math
from typing import Any, Dict, List


SESSION_ORDER = ["Asian", "London", "Overlap", "NewYork", "Rollover"]
DAY_ORDER = ["Mon", "Tue", "Wed", "Thu", "Fri"]
VOL_ORDER = ["Low", "Normal", "High", "NewsSpike"]


def _bucket_stats(trades: List[Dict[str, Any]]) -> Dict[str, Any]:
    count = len(trades)
    if count == 0:
        return {"trades": 0, "wins": 0, "losses": 0, "win_rate": 0.0, "pnl": 0.0, "avg_r": 0.0}
    wins = sum(1 for t in trades if t["pnl"] > 0)
    losses = sum(1 for t in trades if t["pnl"] <= 0)
    pnl = sum(t["pnl"] for t in trades)
    avg_r = sum(t.get("r_multiple", 0.0) for t in trades) / count
    return {
        "trades": count,
        "wins": wins,
        "losses": losses,
        "win_rate": round(wins / count * 100.0, 1),
        "pnl": round(pnl, 2),
        "avg_r": round(avg_r, 2),
    }


def _downsample_equity(curve: List[Dict[str, Any]], max_points: int = 400) -> List[Dict[str, Any]]:
    if len(curve) <= max_points:
        return curve
    step = len(curve) / max_points
    out: List[Dict[str, Any]] = []
    idx = 0.0
    while int(idx) < len(curve):
        out.append(curve[int(idx)])
        idx += step
    if out[-1] != curve[-1]:
        out.append(curve[-1])
    return out


def compute_diagnosis(
    kpis: Dict[str, Any],
    by_hour: List[Dict[str, Any]],
    by_session: List[Dict[str, Any]],
    by_day: List[Dict[str, Any]],
    by_volatility: List[Dict[str, Any]],
    by_direction: List[Dict[str, Any]],
    halted_by_dd: bool = False,
) -> List[Dict[str, str]]:
    """Generate actionable Arabic error-diagnosis insights for a strategy."""
    items: List[Dict[str, str]] = []

    if kpis["total_trades"] == 0:
        return [
            {
                "severity": "high",
                "title": "لا توجد صفقات منفذة",
                "detail": "الاستراتيجية لم تحقق أي شروط دخول خلال الفترة المختبرة.",
                "recommendation": "تحقق من شروط المؤشرات، حجم البيانات، أو فلاتر الجلسات والفولتيليتي.",
            }
        ]

    if halted_by_dd:
        items.append(
            {
                "severity": "high",
                "title": "تم إيقاف البوت بسبب حد أقصى للتراجع (Max Drawdown)",
                "detail": f"وصل التراجع إلى {kpis['max_drawdown_pct']}% وتم تفعيل قاطع الحماية.",
                "recommendation": "خفّض نسبة المخاطرة بالصفقة أو أضف فلاتر للجلسات وأوقات الأخبار قبل إعادة الاختبار.",
            }
        )

    # 1. NewsSpike / Extreme Volatility analysis
    spike_row = next((r for r in by_volatility if r["key"] == "NewsSpike"), None)
    if spike_row and spike_row["trades"] >= 3:
        if spike_row["pnl"] < 0 or spike_row["win_rate"] < 40.0:
            items.append(
                {
                    "severity": "high",
                    "title": "خسائر واضحة وقت الأخبار والتذبذب الحاد (NewsSpike)",
                    "detail": f"سجلت {spike_row['trades']} صفقات وقت التذبذب الحاد بنتيجة {spike_row['pnl']:.2f}$ ونسبة نجاح {spike_row['win_rate']}%.",
                    "recommendation": "فعّل خيار block_extreme_volatility (حظر التداول عند ارتفاع ATR >= 2.2x) وأعد الاختبار لمقارنة التحسن.",
                }
            )
        else:
            items.append(
                {
                    "severity": "info",
                    "title": "أداء إيجابي وقت التذبذب الحاد",
                    "detail": f"الاستراتيجية حققت {spike_row['pnl']:.2f}$ من {spike_row['trades']} صفقات في حالات NewsSpike.",
                    "recommendation": "راقب السبريد الحقيقي على MT5 وقت الأخبار لأن الانزلاق السعري الفعلي قد يقلص هذا الربح.",
                }
            )

    # 2. Worst Session analysis
    active_sessions = [s for s in by_session if s["trades"] >= 3]
    if active_sessions:
        worst_sess = min(active_sessions, key=lambda x: x["pnl"])
        best_sess = max(active_sessions, key=lambda x: x["pnl"])
        if worst_sess["pnl"] < 0:
            items.append(
                {
                    "severity": "high" if worst_sess["pnl"] < -200 else "medium",
                    "title": f"أضعف جلسة تداول: {worst_sess['key']}",
                    "detail": f"خسارة {worst_sess['pnl']:.2f}$ خلال {worst_sess['trades']} صفقات (نسبة نجاح {worst_sess['win_rate']}%).",
                    "recommendation": f"جرّب إيقاف التداول خلال جلسة {worst_sess['key']} والتركيز على جلسة {best_sess['key']} ({best_sess['pnl']:.2f}$).",
                }
            )

    # 3. Worst Hours (UTC)
    losing_hours = [h for h in by_hour if h["trades"] >= 3 and h["pnl"] < 0]
    losing_hours.sort(key=lambda x: x["pnl"])
    if losing_hours:
        top_bad = losing_hours[:3]
        hrs_str = "، ".join(f"{h['hour']:02d}:00 ({h['pnl']:.0f}$)" for h in top_bad)
        items.append(
            {
                "severity": "medium",
                "title": "ساعات دخول خاسرة متكررة (UTC)",
                "detail": f"أسوأ الساعات: {hrs_str}.",
                "recommendation": "استبعد هذه الساعات عبر فلتر الساعات في الإكسبرت أو تحقق إن كانت تتقاطع مع افتتاح جلسات أو أخبار أمريكية.",
            }
        )

    # 4. Worst Day of Week
    active_days = [d for d in by_day if d["trades"] >= 3]
    if active_days:
        worst_day = min(active_days, key=lambda x: x["pnl"])
        if worst_day["pnl"] < -100:
            items.append(
                {
                    "severity": "medium",
                    "title": f"أضعف يوم تداول: {worst_day['key']}",
                    "detail": f"سجل {worst_day['trades']} صفقات بصافي {worst_day['pnl']:.2f}$ (نجاح {worst_day['win_rate']}%).",
                    "recommendation": f"راجع صفقات يوم {worst_day['key']} للتأكد من عدم تزامنها مع أخبار أسبوعية قوية.",
                }
            )

    # 5. Direction imbalance
    dir_map = {d["key"]: d for d in by_direction}
    buy_d = dir_map.get("BUY")
    sell_d = dir_map.get("SELL")
    if buy_d and sell_d and buy_d["trades"] >= 5 and sell_d["trades"] >= 5:
        if buy_d["pnl"] > 0 and sell_d["pnl"] < 0:
            items.append(
                {
                    "severity": "medium",
                    "title": "ضعف في صفقات البيع (SELL)",
                    "detail": f"الشراء حقق {buy_d['pnl']:.2f}$ ({buy_d['win_rate']}%) بينما البيع خسر {sell_d['pnl']:.2f}$ ({sell_d['win_rate']}%).",
                    "recommendation": "أضف فلتر اتجاه أقوى (فريم أعلى H1/H4) قبل السماح بصفقات البيع.",
                }
            )
        elif sell_d["pnl"] > 0 and buy_d["pnl"] < 0:
            items.append(
                {
                    "severity": "medium",
                    "title": "ضعف في صفقات الشراء (BUY)",
                    "detail": f"البيع حقق {sell_d['pnl']:.2f}$ ({sell_d['win_rate']}%) بينما الشراء خسر {buy_d['pnl']:.2f}$ ({buy_d['win_rate']}%).",
                    "recommendation": "أضف فلتر اتجاه أقوى (فريم أعلى H1/H4) قبل السماح بصفقات الشراء.",
                }
            )

    # 6. Profit factor & consecutive losses
    if kpis["profit_factor"] < 1.0:
        items.append(
            {
                "severity": "high",
                "title": f"معامل الربح أقل من 1.0 ({kpis['profit_factor']})",
                "detail": "الاستراتيجية خاسرة إجمالاً بالنسخة الحالية ولا تصلح للتشغيل الحقيقي.",
                "recommendation": "عدّل نسبة الهدف/الوقف (TP/SL) أو أضف الفلاتر الموصى بها أعلاه وأعد الاختبار.",
            }
        )
    elif kpis["profit_factor"] >= 1.3:
        items.append(
            {
                "severity": "info",
                "title": f"معامل ربح واعد ({kpis['profit_factor']})",
                "detail": f"صافي الربح {kpis['net_profit']:.2f}$ ({kpis['return_pct']}%) بأقصى تراجع {kpis['max_drawdown_pct']}%.",
                "recommendation": "الخطوة التالية: التحقق على بيانات MT5 الحقيقية من البروكر على الـ VPS ثم تجربة ديمو.",
            }
        )

    if kpis["max_consecutive_losses"] >= 6:
        items.append(
            {
                "severity": "medium",
                "title": f"سلسلة خسائر متتالية عالية ({kpis['max_consecutive_losses']} صفقات)",
                "detail": "قد يسبب ذلك ضغطاً نفسياً وتراجعاً سريعاً في الرصيد إذا كانت المخاطرة عالية.",
                "recommendation": "التزم بمخاطرة ≤ 1% بالصفقة وحد خسارة يومي 2%–3%.",
            }
        )

    return items


def analyze_strategy_result(raw: Dict[str, Any]) -> Dict[str, Any]:
    """Compute complete KPIs, breakdowns, drawdown curve, and Arabic diagnosis."""
    trades: List[Dict[str, Any]] = raw.get("trades", [])
    initial_balance = float(raw.get("initial_balance", 10000.0))
    final_balance = float(raw.get("final_balance", initial_balance))

    total = len(trades)
    wins_list = [t for t in trades if t["pnl"] > 0]
    losses_list = [t for t in trades if t["pnl"] <= 0]
    gross_profit = sum(t["pnl"] for t in wins_list)
    gross_loss = abs(sum(t["pnl"] for t in losses_list))
    net_profit = final_balance - initial_balance
    return_pct = (net_profit / initial_balance * 100.0) if initial_balance > 0 else 0.0
    win_rate = (len(wins_list) / total * 100.0) if total > 0 else 0.0
    profit_factor = (gross_profit / gross_loss) if gross_loss > 0 else (99.0 if gross_profit > 0 else 0.0)
    expectancy_r = (sum(t.get("r_multiple", 0.0) for t in trades) / total) if total > 0 else 0.0
    avg_win = (gross_profit / len(wins_list)) if wins_list else 0.0
    avg_loss = (-gross_loss / len(losses_list)) if losses_list else 0.0

    # Max drawdown & consecutive losses
    peak = initial_balance
    max_dd_usd = 0.0
    max_dd_pct = 0.0
    cur_bal = initial_balance
    cur_consec = 0
    max_consec = 0

    for t in trades:
        cur_bal += t["pnl"]
        if cur_bal > peak:
            peak = cur_bal
        dd_usd = peak - cur_bal
        dd_pct = (dd_usd / peak * 100.0) if peak > 0 else 0.0
        if dd_usd > max_dd_usd:
            max_dd_usd = dd_usd
        if dd_pct > max_dd_pct:
            max_dd_pct = dd_pct
        if t["pnl"] <= 0:
            cur_consec += 1
            if cur_consec > max_consec:
                max_consec = cur_consec
        else:
            cur_consec = 0

    # Simple trade-level Sharpe estimate
    if total >= 2:
        r_vals = [t.get("r_multiple", 0.0) for t in trades]
        mean_r = sum(r_vals) / total
        var_r = sum((r - mean_r) ** 2 for r in r_vals) / (total - 1)
        std_r = math.sqrt(var_r)
        sharpe = (mean_r / std_r) * math.sqrt(min(total, 252)) if std_r > 1e-9 else 0.0
    else:
        sharpe = 0.0

    kpis = {
        "net_profit": round(net_profit, 2),
        "return_pct": round(return_pct, 2),
        "final_balance": round(final_balance, 2),
        "total_trades": total,
        "wins": len(wins_list),
        "losses": len(losses_list),
        "win_rate": round(win_rate, 1),
        "profit_factor": round(profit_factor, 2),
        "expectancy_r": round(expectancy_r, 2),
        "avg_win": round(avg_win, 2),
        "avg_loss": round(avg_loss, 2),
        "gross_profit": round(gross_profit, 2),
        "gross_loss": round(gross_loss, 2),
        "max_drawdown_pct": round(max_dd_pct, 2),
        "max_drawdown_usd": round(max_dd_usd, 2),
        "max_consecutive_losses": max_consec,
        "sharpe_ratio": round(sharpe, 2),
        "skipped_news_spikes": raw.get("skipped_news_spikes", 0),
        "skipped_daily_limit": raw.get("skipped_daily_limit", 0),
    }

    # Breakdowns
    by_hour: List[Dict[str, Any]] = []
    for hr in range(24):
        ht = [t for t in trades if t.get("hour_utc") == hr]
        row = _bucket_stats(ht)
        row["hour"] = hr
        row["key"] = f"{hr:02d}:00"
        by_hour.append(row)

    by_session: List[Dict[str, Any]] = []
    for sess in SESSION_ORDER:
        st = [t for t in trades if t.get("session") == sess]
        row = _bucket_stats(st)
        row["key"] = sess
        by_session.append(row)

    by_day: List[Dict[str, Any]] = []
    for d in DAY_ORDER:
        dt = [t for t in trades if t.get("day_of_week") == d]
        row = _bucket_stats(dt)
        row["key"] = d
        by_day.append(row)

    by_volatility: List[Dict[str, Any]] = []
    for v in VOL_ORDER:
        vt = [t for t in trades if t.get("volatility_regime") == v]
        row = _bucket_stats(vt)
        row["key"] = v
        by_volatility.append(row)

    by_direction: List[Dict[str, Any]] = []
    for d in ("BUY", "SELL"):
        dt = [t for t in trades if t.get("direction") == d]
        row = _bucket_stats(dt)
        row["key"] = d
        by_direction.append(row)

    exit_reasons = sorted({t.get("exit_reason", "Other") for t in trades})
    by_exit_reason: List[Dict[str, Any]] = []
    for er in exit_reasons:
        et = [t for t in trades if t.get("exit_reason") == er]
        row = _bucket_stats(et)
        row["key"] = er
        by_exit_reason.append(row)

    equity_curve = raw.get("equity_curve", [])
    if not equity_curve:
        bal = initial_balance
        pk = initial_balance
        equity_curve = [{"time": "Start", "equity": round(bal, 2), "drawdown_pct": 0.0}]
        for t in trades:
            bal += t["pnl"]
            if bal > pk:
                pk = bal
            ddp = (pk - bal) / pk * 100.0 if pk > 0 else 0.0
            equity_curve.append({"time": t["exit_time"], "equity": round(bal, 2), "drawdown_pct": round(ddp, 2)})
    else:
        equity_curve = [{"time": "Start", "equity": round(initial_balance, 2), "drawdown_pct": 0.0}] + equity_curve

    diagnosis = compute_diagnosis(
        kpis=kpis,
        by_hour=by_hour,
        by_session=by_session,
        by_day=by_day,
        by_volatility=by_volatility,
        by_direction=by_direction,
        halted_by_dd=bool(raw.get("halted_by_dd", False)),
    )

    return {
        "key": raw["key"],
        "name": raw["name"],
        "name_ar": raw.get("name_ar", raw["name"]),
        "description_ar": raw.get("description_ar", ""),
        "kpis": kpis,
        "by_hour": by_hour,
        "by_session": by_session,
        "by_day": by_day,
        "by_volatility": by_volatility,
        "by_direction": by_direction,
        "by_exit_reason": by_exit_reason,
        "equity_curve": _downsample_equity(equity_curve, 400),
        "diagnosis": diagnosis,
        "trades": trades,
    }
