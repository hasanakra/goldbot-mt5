(() => {
  const CHART_COLORS = ["#f59e0b", "#38bdf8", "#a78bfa", "#10b981"];
  const chartInstances = {};
  let reportData = null;
  let liveStatus = null;
  let vpsPanelAvailable = false;
  let livePollTimer = null;
  let lastAlertId = 0;
  const initialTab = new URLSearchParams(window.location.search).get("tab");
  let activeStrategyKey = initialTab === "live" ? "live" : "overview";

  function destroyChart(id) {
    if (chartInstances[id]) {
      chartInstances[id].destroy();
      delete chartInstances[id];
    }
  }

  function fmtMoney(v) {
    const sign = v > 0 ? "+" : "";
    return `${sign}${Number(v).toFixed(2)}$`;
  }

  function moneyClass(v) {
    return Number(v) > 0 ? "pos" : Number(v) < 0 ? "neg" : "";
  }

  async function loadData(forceFresh = false) {
    if (!forceFresh && window.BACKTEST_RESULTS) return window.BACKTEST_RESULTS;
    const url = forceFresh ? `data/results.json?t=${Date.now()}` : "data/results.json";
    try {
      const res = await fetch(url, { cache: "no-store" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return await res.json();
    } catch (err) {
      if (window.BACKTEST_RESULTS) return window.BACKTEST_RESULTS;
      throw err;
    }
  }

  async function loadLiveStatus(forceFresh = false) {
    if (!forceFresh && window.LIVE_MT5_STATUS) return window.LIVE_MT5_STATUS;
    const url = forceFresh ? `data/live_status.json?t=${Date.now()}` : "data/live_status.json";
    try {
      const res = await fetch(url, { cache: "no-store" });
      if (res.status === 401 && window.location.pathname !== "/login") {
        window.location.href = "/login";
        return liveStatus || { connected: false, open_positions: [] };
      }
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return await res.json();
    } catch (err) {
      if (forceFresh && liveStatus && liveStatus.connected) return liveStatus;
      if (window.LIVE_MT5_STATUS) return window.LIVE_MT5_STATUS;
      return { connected: false, status_message_ar: "لم يتم العثور على ملف الحالة الحية بعد.", open_positions: [] };
    }
  }

  function renderLiveView(status) {
    const data = status || { connected: false, open_positions: [] };
    const pill = document.getElementById("liveStatusPill");
    const dot = document.getElementById("liveStatusDot");
    const text = document.getElementById("liveStatusText");
    const updated = document.getElementById("liveUpdatedAt");
    const msg = document.getElementById("liveStatusMessage");

    const isConnected = Boolean(data.connected);
    pill.className = `live-status-pill ${isConnected ? "connected" : "waiting"}`;
    dot.className = `status-dot ${isConnected ? "connected" : "waiting"}`;
    text.textContent = isConnected
      ? (data.algo_trading_enabled ? "متصل وشغال (Algo Trading مفعّل)" : "متصل (Algo Trading متوقف)")
      : "بانتظار الربط مع MT5";
    updated.textContent = `آخر تحديث: ${data.updated_at_utc || "-"}`;
    msg.textContent = isConnected
      ? `الحساب يعمل على الرمز ${data.symbol || "XAUUSD"} (${data.timeframe || "H1"}) باستراتيجية ${data.strategy || "session_breakout"}.`
      : (data.status_message_ar || "بانتظار تشغيل GoldBot_EA v2.10 على حساب MT5 Demo في الـ VPS ومزامنة البيانات.");

    const grid = document.getElementById("liveAccountGrid");
    grid.innerHTML = [
      { label: "رقم الحساب (Login)", val: data.account_login ? data.account_login : "-", cls: "" },
      { label: "السيرفر (Server)", val: data.broker_server || "-", cls: "" },
      { label: "نوع الحساب", val: data.account_mode || "DEMO", cls: "" },
      { label: "الرصيد (Balance)", val: isConnected ? fmtMoney(data.balance || 0).replace("+", "") : "-", cls: "" },
      { label: "السيولة (Equity)", val: isConnected ? fmtMoney(data.equity || 0).replace("+", "") : "-", cls: "" },
      { label: "الربح العائم", val: isConnected ? fmtMoney(data.floating_pnl || 0) : "-", cls: isConnected ? moneyClass(data.floating_pnl || 0) : "" },
      { label: "الهامش المتاح", val: isConnected ? fmtMoney(data.free_margin || 0).replace("+", "") : "-", cls: "" },
      { label: "الرافعة المالية", val: data.leverage ? `1:${data.leverage}` : "-", cls: "" },
    ]
      .map(
        (item) =>
          `<div class="kpi"><div class="label">${item.label}</div><div class="value ${item.cls}" style="font-size:1rem;">${item.val}</div></div>`
      )
      .join("");

    const diagBox = document.getElementById("liveDiagBox");
    if (diagBox) {
      const d = data.diagnostics;
      if (isConnected && d && typeof d === "object") {
        const esc = (s) =>
          String(s ?? "")
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;");
        const spreadHigh = d.max_spread_points > 0 && d.spread_points > d.max_spread_points;
        const spreadColor = spreadHigh ? "#ef4444" : "#10b981";
        const errHtml = d.last_order_error
          ? `<div style="margin-top:6px;color:#ef4444;"><strong>⚠️ آخر خطأ أمر:</strong> <span dir="ltr">${esc(d.last_order_error)}</span></div>`
          : "";
        const slots = Array.isArray(data.timeframe_slots) ? data.timeframe_slots : [];
        const slotsHtml =
          slots.length > 1
            ? `<div style="margin-top:10px;display:grid;gap:6px;">` +
              slots
                .map(
                  (s) =>
                    `<div style="padding:7px 10px;background:rgba(15,23,42,0.55);border:1px solid var(--border);border-radius:8px;font-size:0.79rem;" dir="ltr">` +
                    `<div style="display:flex;flex-wrap:wrap;justify-content:space-between;gap:6px;">` +
                    `<strong style="color:var(--gold);">⏱ ${esc(s.timeframe)}</strong>` +
                    `<span style="color:var(--muted);">Eval: ${s.bars_evaluated ?? 0} | ATR: ${Number(s.atr_ratio || 0).toFixed(2)}x | Open: ${s.open_count ?? 0}</span>` +
                    `<span style="color:#93c5fd;">${esc(s.status || "Monitoring")}</span>` +
                    `</div>` +
                    (s.strategy_diag
                      ? `<div style="margin-top:3px;color:var(--text);font-family:monospace;">${esc(s.strategy_diag)}</div>`
                      : "") +
                    (s.last_order_error
                      ? `<div style="margin-top:3px;color:#ef4444;">⚠️ ${esc(s.last_order_error)}</div>`
                      : "") +
                    `</div>`
                )
                .join("") +
              `</div>`
            : d.strategy_diag
            ? `<div style="margin-top:6px;color:var(--text);font-family:monospace;font-size:0.8rem;" dir="ltr">${esc(d.strategy_diag)}</div>`
            : "";
        diagBox.style.display = "block";
        diagBox.innerHTML =
          `<div style="display:flex;flex-wrap:wrap;justify-content:space-between;gap:8px;margin-bottom:6px;">` +
          `<strong>🩺 تشخيص الإكسبرت الحي (v${esc(data.ea_version || "2.20")})</strong>` +
          `<span dir="ltr" style="color:var(--gold);">${esc(slots.length > 1 ? `Parallel: ${slots.map((s) => s.timeframe).join(" + ")}` : (d.status || "Monitoring"))}</span>` +
          `</div>` +
          `<div style="display:flex;flex-wrap:wrap;gap:12px;color:var(--muted);" dir="ltr">` +
          `<span>Bid/Ask: <strong style="color:var(--text);">${Number(d.bid || 0).toFixed(d.digits || 2)} / ${Number(d.ask || 0).toFixed(d.digits || 2)}</strong></span>` +
          `<span>Spread: <strong style="color:${spreadColor};">${d.spread_points ?? "-"} / ${d.max_spread_points ?? "-"} pts</strong></span>` +
          `<span>Bars: <strong style="color:var(--text);">${d.bars_count ?? "-"}</strong></span>` +
          `<span>Ticks: <strong style="color:var(--text);">${d.ticks_count ?? 0}</strong></span>` +
          `<span>Evaluated: <strong style="color:var(--text);">${d.bars_evaluated ?? 0}</strong></span>` +
          `<span>ATR Ratio: <strong style="color:var(--text);">${Number(d.atr_ratio || 0).toFixed(2)}x</strong></span>` +
          (data.risk_per_trade_pct != null
            ? `<span>Risk: <strong style="color:var(--text);">${Number(data.risk_per_trade_pct).toFixed(1)}%</strong></span>`
            : "") +
          (data.daily_loss_limit_pct != null
            ? `<span>Loss Limit: <strong style="color:var(--text);">${Number(data.daily_loss_limit_pct).toFixed(0)}% / DD ${Number(data.max_drawdown_pct ?? data.daily_loss_limit_pct).toFixed(0)}%</strong></span>`
            : "") +
          `</div>` +
          slotsHtml +
          errHtml;
      } else {
        diagBox.style.display = "none";
      }
    }

    const tbody = document.querySelector("#openPositionsTable tbody");
    const positions = Array.isArray(data.open_positions) ? data.open_positions : [];
    if (positions.length === 0) {
      tbody.innerHTML = `<tr><td colspan="11" style="text-align:center;color:var(--muted);padding:18px;">${
        isConnected ? "لا توجد صفقات مفتوحة حالياً." : "بانتظار مزامنة بيانات MT5 لعرض الصفقات المفتوحة."
      }</td></tr>`;
      return;
    }

    tbody.innerHTML = positions
      .map(
        (p) => `
        <tr>
          <td>${p.ticket}</td>
          <td><strong>${p.symbol}</strong>${p.timeframe ? ` <span class="badge" style="font-size:0.72rem;padding:2px 6px;">${p.timeframe}</span>` : ""}</td>
          <td><span class="pill ${p.direction === "BUY" ? "buy" : "sell"}">${p.direction}</span></td>
          <td>${Number(p.lots).toFixed(2)}</td>
          <td>${p.open_price}</td>
          <td>${p.current_price}</td>
          <td>${p.sl}</td>
          <td>${p.tp}</td>
          <td class="${moneyClass(p.profit)}">${fmtMoney(p.profit)}</td>
          <td>${p.open_time}</td>
          <td>${p.is_bot ? "🤖 " : ""}${p.comment || "-"}</td>
        </tr>
      `
      )
      .join("");
  }

  function renderActiveView() {
    if (!reportData) return;
    renderMeta(reportData.meta);
    renderTabs(reportData.strategies);
    const overviewEl = document.getElementById("overviewView");
    const liveEl = document.getElementById("liveView");
    const detailEl = document.getElementById("detailView");
    if (activeStrategyKey === "overview") {
      overviewEl.classList.add("active");
      liveEl.classList.remove("active");
      detailEl.classList.remove("active");
      renderOverview(reportData);
    } else if (activeStrategyKey === "live") {
      overviewEl.classList.remove("active");
      liveEl.classList.add("active");
      detailEl.classList.remove("active");
      renderLiveView(liveStatus);
    } else {
      const strat = reportData.strategies.find((s) => s.key === activeStrategyKey) || reportData.strategies[0];
      activeStrategyKey = strat.key;
      overviewEl.classList.remove("active");
      liveEl.classList.remove("active");
      detailEl.classList.add("active");
      renderDetail(strat);
    }
  }

  function renderMeta(meta) {
    document.getElementById("metaSubtitle").textContent =
      `الأصل: ${meta.symbol} | الفريم: ${meta.timeframe} | الفترة: ${meta.date_from} → ${meta.date_to} | تم التحديث: ${meta.generated_at}`;

    const badges = document.getElementById("metaBadges");
    badges.innerHTML = [
      `<span class="badge gold">رأس المال: ${meta.initial_balance}$</span>`,
      `<span class="badge">المخاطرة: ${meta.risk_per_trade_pct}%</span>`,
      `<span class="badge">حد يومي: ${meta.daily_loss_limit_pct}%</span>`,
      `<span class="badge">حظر الأخبار: ${meta.block_extreme_volatility ? "مفعّل" : "معطّل"}</span>`,
    ].join("");

    const banner = document.getElementById("sourceBanner");
    const isSample = meta.data_source === "synthetic_sample";
    banner.className = `source-banner ${isSample ? "sample" : "live"}`;
    banner.textContent = isSample
      ? `⚠️ مصدر البيانات: ${meta.data_source_label_ar}`
      : `✅ مصدر البيانات: ${meta.data_source_label_ar}`;
  }

  function renderTabs(strategies) {
    const nav = document.getElementById("strategyTabs");
    const btns = [
      { key: "overview", label: "📊 مقارنة شاملة" },
      { key: "live", label: "📡 الحساب الحي (Live MT5)" },
      ...strategies.map((s) => ({ key: s.key, label: s.name_ar })),
    ];
    nav.innerHTML = btns
      .map(
        (b) =>
          `<button class="tab-btn ${b.key === activeStrategyKey ? "active" : ""}" data-key="${b.key}">${b.label}</button>`
      )
      .join("");

    nav.querySelectorAll(".tab-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        activeStrategyKey = btn.dataset.key;
        renderActiveView();
      });
    });
  }

  function renderOverview(data) {
    const tbody = document.querySelector("#comparisonTable tbody");
    tbody.innerHTML = data.strategies
      .map((s) => {
        const k = s.kpis;
        return `
          <tr>
            <td><strong>${s.name_ar}</strong><div class="muted" style="margin:0;font-size:0.78rem">${s.name}</div></td>
            <td>${k.total_trades}</td>
            <td>${k.win_rate}%</td>
            <td class="${moneyClass(k.net_profit)}">${fmtMoney(k.net_profit)}</td>
            <td class="${moneyClass(k.return_pct)}">${k.return_pct}%</td>
            <td class="${k.profit_factor >= 1 ? "pos" : "neg"}">${k.profit_factor}</td>
            <td class="neg">-${k.max_drawdown_pct}%</td>
            <td class="${moneyClass(k.expectancy_r)}">${k.expectancy_r}R</td>
            <td>${k.max_consecutive_losses}</td>
          </tr>
        `;
      })
      .join("");

    destroyChart("compareEquityChart");
    const maxLen = Math.max(...data.strategies.map((s) => s.equity_curve.length), 1);
    const labels = Array.from({ length: maxLen }, (_, i) => i);
    const datasets = data.strategies.map((s, idx) => ({
      label: s.name_ar,
      data: s.equity_curve.map((p) => p.equity),
      borderColor: CHART_COLORS[idx % CHART_COLORS.length],
      backgroundColor: "transparent",
      borderWidth: 2,
      pointRadius: 0,
      tension: 0.2,
    }));

    chartInstances["compareEquityChart"] = new Chart(
      document.getElementById("compareEquityChart"),
      {
        type: "line",
        data: { labels, datasets },
        options: {
          responsive: true,
          maintainAspectRatio: false,
          plugins: { legend: { labels: { color: "#e2e8f0" } } },
          scales: {
            x: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.1)" } },
            y: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.1)" } },
          },
        },
      }
    );
  }

  function makeBarChart(id, labels, values, labelText) {
    destroyChart(id);
    const colors = values.map((v) => (v >= 0 ? "rgba(16, 185, 129, 0.8)" : "rgba(239, 68, 68, 0.8)"));
    chartInstances[id] = new Chart(document.getElementById(id), {
      type: "bar",
      data: {
        labels,
        datasets: [{ label: labelText, data: values, backgroundColor: colors, borderRadius: 4 }],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        plugins: { legend: { display: false } },
        scales: {
          x: { ticks: { color: "#94a3b8", maxRotation: 45 }, grid: { display: false } },
          y: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.1)" } },
        },
      },
    });
  }

  function renderTradesTable(strat) {
    const fRes = document.getElementById("filterResult").value;
    const fDir = document.getElementById("filterDir").value;
    const fSess = document.getElementById("filterSession").value;
    const fVol = document.getElementById("filterVol").value;

    const filtered = strat.trades.filter((t) => {
      if (fRes === "win" && t.pnl <= 0) return false;
      if (fRes === "loss" && t.pnl > 0) return false;
      if (fDir !== "all" && t.direction !== fDir) return false;
      if (fSess !== "all" && t.session !== fSess) return false;
      if (fVol !== "all" && t.volatility_regime !== fVol) return false;
      return true;
    });

    const tbody = document.querySelector("#tradesTable tbody");
    tbody.innerHTML = filtered
      .slice()
      .reverse()
      .slice(0, 200)
      .map(
        (t) => `
        <tr>
          <td>${t.id}</td>
          <td><span class="pill ${t.direction === "BUY" ? "buy" : "sell"}">${t.direction}</span></td>
          <td>${t.entry_time}</td>
          <td>${t.session}</td>
          <td>${
            t.volatility_regime === "NewsSpike"
              ? `<span class="pill spike">NewsSpike (${t.atr_ratio}x)</span>`
              : `${t.volatility_regime} (${t.atr_ratio}x)`
          }</td>
          <td>${t.entry_price}</td>
          <td>${t.exit_price}</td>
          <td>${t.lots}</td>
          <td class="${moneyClass(t.pnl)}">${fmtMoney(t.pnl)}</td>
          <td class="${moneyClass(t.r_multiple)}">${t.r_multiple}R</td>
          <td>${t.exit_reason}</td>
        </tr>
      `
      )
      .join("");
  }

  function renderDetail(strat) {
    document.getElementById("stratTitle").textContent = `${strat.name_ar} (${strat.name})`;
    document.getElementById("stratDesc").textContent = strat.description_ar;

    const k = strat.kpis;
    document.getElementById("kpiGrid").innerHTML = [
      { label: "صافي الربح", val: fmtMoney(k.net_profit), cls: moneyClass(k.net_profit) },
      { label: "العائد %", val: `${k.return_pct}%`, cls: moneyClass(k.return_pct) },
      { label: "إجمالي الصفقات", val: k.total_trades, cls: "" },
      { label: "نسبة النجاح", val: `${k.win_rate}%`, cls: k.win_rate >= 45 ? "pos" : "neg" },
      { label: "معامل الربح (PF)", val: k.profit_factor, cls: k.profit_factor >= 1 ? "pos" : "neg" },
      { label: "أقصى تراجع", val: `-${k.max_drawdown_pct}%`, cls: "neg" },
      { label: "متوسط R", val: `${k.expectancy_r}R`, cls: moneyClass(k.expectancy_r) },
      { label: "أقصى خسائر متتالية", val: k.max_consecutive_losses, cls: "" },
      { label: "مؤشر شارب", val: k.sharpe_ratio, cls: moneyClass(k.sharpe_ratio) },
      { label: "صفقات محجوبة (أخبار)", val: k.skipped_news_spikes, cls: "" },
    ]
      .map(
        (item) =>
          `<div class="kpi"><div class="label">${item.label}</div><div class="value ${item.cls}">${item.val}</div></div>`
      )
      .join("");

    // Automated Diagnosis
    const diagList = document.getElementById("diagnosisList");
    diagList.innerHTML = strat.diagnosis
      .map(
        (d) => `
        <div class="diag-item ${d.severity}">
          <div class="diag-title">${d.title}</div>
          <div class="diag-detail">${d.detail}</div>
          <div class="diag-rec">💡 التوصية: ${d.recommendation}</div>
        </div>
      `
      )
      .join("");

    // Equity & Drawdown curves
    const eqLabels = strat.equity_curve.map((p) => p.time);
    destroyChart("equityChart");
    chartInstances["equityChart"] = new Chart(document.getElementById("equityChart"), {
      type: "line",
      data: {
        labels: eqLabels,
        datasets: [
          {
            label: "الرصيد ($)",
            data: strat.equity_curve.map((p) => p.equity),
            borderColor: "#10b981",
            backgroundColor: "rgba(16, 185, 129, 0.12)",
            fill: true,
            borderWidth: 2,
            pointRadius: 0,
          },
        ],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        plugins: { legend: { display: false } },
        scales: {
          x: { ticks: { display: false }, grid: { display: false } },
          y: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.1)" } },
        },
      },
    });

    destroyChart("drawdownChart");
    chartInstances["drawdownChart"] = new Chart(document.getElementById("drawdownChart"), {
      type: "line",
      data: {
        labels: eqLabels,
        datasets: [
          {
            label: "التراجع (%)",
            data: strat.equity_curve.map((p) => -p.drawdown_pct),
            borderColor: "#ef4444",
            backgroundColor: "rgba(239, 68, 68, 0.18)",
            fill: true,
            borderWidth: 1.5,
            pointRadius: 0,
          },
        ],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        plugins: { legend: { display: false } },
        scales: {
          x: { ticks: { display: false }, grid: { display: false } },
          y: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.1)" } },
        },
      },
    });

    // Breakdown bar charts
    makeBarChart(
      "hourlyChart",
      strat.by_hour.map((h) => h.key),
      strat.by_hour.map((h) => h.pnl),
      "الربح ($)"
    );
    makeBarChart(
      "sessionChart",
      strat.by_session.map((s) => `${s.key} (${s.trades})`),
      strat.by_session.map((s) => s.pnl),
      "الربح ($)"
    );
    makeBarChart(
      "volatilityChart",
      strat.by_volatility.map((v) => `${v.key} (${v.trades})`),
      strat.by_volatility.map((v) => v.pnl),
      "الربح ($)"
    );
    makeBarChart(
      "dayChart",
      strat.by_day.map((d) => `${d.key} (${d.trades})`),
      strat.by_day.map((d) => d.pnl),
      "الربح ($)"
    );

    // Direction & Exit Reason tables
    document.querySelector("#directionTable tbody").innerHTML = strat.by_direction
      .map(
        (d) =>
          `<tr><td>${d.key}</td><td>${d.trades}</td><td>${d.win_rate}%</td><td class="${moneyClass(d.pnl)}">${fmtMoney(d.pnl)}</td></tr>`
      )
      .join("");

    document.querySelector("#exitTable tbody").innerHTML = strat.by_exit_reason
      .map(
        (e) =>
          `<tr><td>${e.key}</td><td>${e.trades}</td><td>${e.win_rate}%</td><td class="${moneyClass(e.pnl)}">${fmtMoney(e.pnl)}</td></tr>`
      )
      .join("");

    // Wire filters
    ["filterResult", "filterDir", "filterSession", "filterVol"].forEach((fid) => {
      const el = document.getElementById(fid);
      el.onchange = () => renderTradesTable(strat);
    });
    renderTradesTable(strat);
  }

  const refreshBtn = document.getElementById("refreshBtn");
  if (refreshBtn) {
    refreshBtn.addEventListener("click", async () => {
      refreshBtn.disabled = true;
      refreshBtn.textContent = "⏳ جاري التحديث...";
      try {
        const [data, live] = await Promise.all([loadData(true), loadLiveStatus(true)]);
        reportData = data;
        liveStatus = live;
        renderActiveView();
      } catch (err) {
        console.error("Refresh failed:", err);
      } finally {
        refreshBtn.disabled = false;
        refreshBtn.textContent = "🔄 تحديث";
      }
    });
  }

  function playAlertBeep() {
    try {
      const ctx = new (window.AudioContext || window.webkitAudioContext)();
      const osc = ctx.createOscillator();
      const gain = ctx.createGain();
      osc.type = "sine";
      osc.frequency.value = 880;
      gain.gain.value = 0.08;
      osc.connect(gain);
      gain.connect(ctx.destination);
      osc.start();
      setTimeout(() => { osc.stop(); ctx.close(); }, 180);
    } catch (_) {}
  }

  function renderRecentAlerts(alerts) {
    const listEl = document.getElementById("recentAlertsList");
    if (!listEl) return;
    if (!Array.isArray(alerts) || alerts.length === 0) {
      listEl.innerHTML = `<div class="muted" style="font-size:0.8rem;">لا توجد تنبيهات بعد — سيظهر هنا كل فتح أو إغلاق صفقة.</div>`;
      return;
    }
    const maxId = Math.max(...alerts.map((a) => a.id || 0));
    if (lastAlertId > 0 && maxId > lastAlertId) {
      playAlertBeep();
    }
    lastAlertId = maxId;
    listEl.innerHTML = alerts
      .slice(0, 5)
      .map(
        (a) =>
          `<div style="background:var(--panel-alt);border:1px solid var(--border);border-radius:8px;padding:8px 10px;font-size:0.82rem;">` +
          `<div style="display:flex;justify-content:space-between;gap:8px;"><strong>${a.title}</strong><span class="muted" style="margin:0;font-size:0.75rem;">${a.time}</span></div>` +
          `<div class="muted" style="margin:2px 0 0;font-size:0.78rem;white-space:pre-line;">${a.message}</div>` +
          `</div>`
      )
      .join("");
  }

  async function refreshAlerts() {
    try {
      const r = await fetch("/api/alerts", { cache: "no-store" });
      if (!r.ok) return;
      const j = await r.json();
      const topicEl = document.getElementById("alertTopic");
      const enabledEl = document.getElementById("alertEnabled");
      if (topicEl && !topicEl.matches(":focus")) topicEl.value = j.topic || "";
      if (enabledEl) enabledEl.checked = Boolean(j.enabled);
      renderRecentAlerts(j.recent_alerts || []);
    } catch (_) {}
  }

  async function detectVpsPanel() {
    if (window.location.protocol === "file:" || window.location.hostname.endsWith("github.io")) {
      return;
    }
    try {
      const res = await fetch("/api/health", { cache: "no-store" });
      if (!res.ok) return;
      const info = await res.json();
      if (!info || !info.panel) return;
      vpsPanelAvailable = true;
      const card = document.getElementById("vpsControlCard");
      const text = document.getElementById("vpsContainerText");
      const vncBtn = document.getElementById("btnOpenVnc");
      if (card) card.style.display = "block";
      if (text) text.textContent = info.container_status || "goldbot-mt5";
      if (vncBtn) vncBtn.href = `${window.location.protocol}//${window.location.hostname}:${info.vnc_port || 3000}`;

      const out = document.getElementById("vpsActionOutput");
      const runAction = async (endpoint, label) => {
        if (out) {
          out.style.display = "block";
          out.textContent = `⏳ ${label}...`;
        }
        try {
          const r = await fetch(endpoint, { method: "POST" });
          const j = await r.json();
          if (out) out.textContent = (j.ok ? "✅ تم بنجاح:\n" : "❌ حدث خطأ:\n") + (j.output || j.error || "");
          await detectVpsPanel();
        } catch (err) {
          if (out) out.textContent = `❌ تعذر الاتصال: ${err.message}`;
        }
      };

      const deployBtn = document.getElementById("btnDeployEa");
      const restartBtn = document.getElementById("btnRestartMt5");
      const viewLogsBtn = document.getElementById("btnViewLogs");
      if (deployBtn && !deployBtn.dataset.bound) {
        deployBtn.dataset.bound = "1";
        deployBtn.addEventListener("click", () => runAction("/api/deploy-ea", "جاري تحديث وترجمة GoldBot_EA"));
      }
      if (restartBtn && !restartBtn.dataset.bound) {
        restartBtn.dataset.bound = "1";
        restartBtn.addEventListener("click", () => runAction("/api/restart-mt5", "جاري إعادة تشغيل حاوية MT5"));
      }
      if (viewLogsBtn && !viewLogsBtn.dataset.bound) {
        viewLogsBtn.dataset.bound = "1";
        viewLogsBtn.addEventListener("click", async () => {
          if (out) {
            out.style.display = "block";
            out.textContent = "⏳ جاري قراءة سجل MT5...";
          }
          try {
            const r = await fetch("/api/mt5-logs", { cache: "no-store" });
            const j = await r.json();
            if (out) out.textContent = j.output || j.error || "لا يوجد سجل.";
          } catch (err) {
            if (out) out.textContent = `❌ تعذر قراءة السجل: ${err.message}`;
          }
        });
      }

      const quickTfSel = document.getElementById("quickTimeframe");
      const quickStratSel = document.getElementById("quickStrategy");
      const quickRiskSel = document.getElementById("quickRisk");
      const quickMaxLossSel = document.getElementById("quickMaxLoss");
      const quickSymInput = document.getElementById("quickSymbol");
      if (quickTfSel && liveStatus && liveStatus.timeframe) {
        const cleanTf = String(liveStatus.timeframe).replace("PERIOD_", "").replace(/\+/g, ",").toUpperCase();
        if ([...quickTfSel.options].some((o) => o.value === cleanTf)) quickTfSel.value = cleanTf;
      }
      if (quickStratSel && liveStatus && liveStatus.strategy) {
        const sMap = { session_breakout: "0", trend_pullback: "1", mean_reversion: "2" };
        if (sMap[liveStatus.strategy] !== undefined) quickStratSel.value = sMap[liveStatus.strategy];
      }
      if (quickRiskSel && liveStatus && liveStatus.risk_per_trade_pct != null) {
        const rVal = Number(liveStatus.risk_per_trade_pct).toFixed(1);
        if ([...quickRiskSel.options].some((o) => o.value === rVal)) quickRiskSel.value = rVal;
      }
      if (quickMaxLossSel && liveStatus && liveStatus.daily_loss_limit_pct != null) {
        const mlVal = String(Math.round(Number(liveStatus.daily_loss_limit_pct)));
        if ([...quickMaxLossSel.options].some((o) => o.value === mlVal)) quickMaxLossSel.value = mlVal;
      }
      if (quickSymInput && liveStatus && liveStatus.symbol) {
        quickSymInput.value = liveStatus.symbol;
      }

      const changeTfBtn = document.getElementById("btnChangeTf");
      if (changeTfBtn && !changeTfBtn.dataset.bound) {
        changeTfBtn.dataset.bound = "1";
        changeTfBtn.addEventListener("click", async () => {
          const timeframe = quickTfSel ? quickTfSel.value : "H1";
          const strategy_mode = quickStratSel ? Number(quickStratSel.value) : 0;
          const risk_pct = quickRiskSel ? Number(quickRiskSel.value) : 0.5;
          const max_loss_pct = quickMaxLossSel ? Number(quickMaxLossSel.value) : 50;
          const symbol = quickSymInput ? (quickSymInput.value.trim().toUpperCase() || "XAUUSD") : "XAUUSD";
          changeTfBtn.disabled = true;
          if (out) {
            out.style.display = "block";
            out.textContent = `⚡ جاري التطبيق الفوري: ${timeframe} (${symbol})...`;
          }
          try {
            const r = await fetch("/api/change-timeframe", {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ timeframe, symbol, strategy_mode, risk_pct, max_loss_pct }),
            });
            const j = await r.json();
            if (out) out.textContent = (j.ok ? "✅ " : "❌ ") + (j.output || j.error || "");
            const refreshNow = async () => {
              liveStatus = await loadLiveStatus(true);
              renderLiveView(liveStatus);
            };
            setTimeout(refreshNow, j.instant ? 6000 : 20000);
            if (j.instant) setTimeout(refreshNow, 12000);
          } catch (err) {
            if (out) out.textContent = `❌ تعذر تغيير الفريم: ${err.message}`;
          } finally {
            changeTfBtn.disabled = false;
          }
        });
      }

      const accForm = document.getElementById("connectAccountForm");
      if (accForm && !accForm.dataset.bound) {
        accForm.dataset.bound = "1";
        accForm.addEventListener("submit", async (e) => {
          e.preventDefault();
          const login = document.getElementById("accLogin").value.trim();
          const pwInput = document.getElementById("accPassword");
          const password = pwInput.value;
          const server = document.getElementById("accServer").value.trim();
          const symbol = document.getElementById("accSymbol").value.trim().toUpperCase() || "XAUUSD";
          const timeframe = document.getElementById("accTimeframe").value || "H1";
          const btn = document.getElementById("btnConnectAccount");
          if (btn) btn.disabled = true;
          if (out) {
            out.style.display = "block";
            out.textContent = "⏳ جاري ربط الحساب وتشغيل GoldBot_EA...";
          }
          try {
            const r = await fetch("/api/connect-account", {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ login, password, server, symbol, timeframe }),
            });
            pwInput.value = "";
            const j = await r.json();
            if (out) out.textContent = (j.ok ? "✅ " : "❌ ") + (j.output || j.error || "");
            setTimeout(async () => {
              liveStatus = await loadLiveStatus(true);
              renderLiveView(liveStatus);
            }, 5000);
          } catch (err) {
            pwInput.value = "";
            if (out) out.textContent = `❌ تعذر الربط: ${err.message}`;
          } finally {
            if (btn) btn.disabled = false;
          }
        });
      }

      await refreshAlerts();

      const setupWebPush = async () => {
        const statusEl = document.getElementById("webPushStatus");
        const btnEnable = document.getElementById("btnEnablePush");
        const btnTest = document.getElementById("btnTestPush");
        const btnDisable = document.getElementById("btnDisablePush");
        if (!statusEl) return;

        const urlBase64ToUint8Array = (base64String) => {
          const padding = "=".repeat((4 - (base64String.length % 4)) % 4);
          const base64 = (base64String + padding).replace(/-/g, "+").replace(/_/g, "/");
          const rawData = window.atob(base64);
          const outputArray = new Uint8Array(rawData.length);
          for (let i = 0; i < rawData.length; ++i) outputArray[i] = rawData.charCodeAt(i);
          return outputArray;
        };

        let serverKey = "";
        let serverSubs = 0;
        let serverAvail = false;
        try {
          const kr = await fetch("/api/push/public-key", { cache: "no-store" });
          if (kr.ok) {
            const kj = await kr.json();
            serverAvail = Boolean(kj.available);
            serverKey = kj.public_key || "";
            serverSubs = kj.subscribers_count || 0;
          }
        } catch (_) {}

        if (!window.isSecureContext) {
          statusEl.textContent = "⚠️ هذا الرابط يعمل عبر http:// — افتح رابط https:// لتفعيل إشعارات الآيفون والأندرويد المباشرة.";
          if (btnEnable) btnEnable.disabled = true;
          return;
        }
        if (!serverAvail || !serverKey) {
          statusEl.textContent = "⚠️ مكتبة الإشعارات (pywebpush) غير مفعلة على السيرفر بعد — شغّل setup_https_pwa.sh.";
          if (btnEnable) btnEnable.disabled = true;
          return;
        }
        if (!("serviceWorker" in navigator) || !("PushManager" in window)) {
          statusEl.textContent = "📱 على الآيفون: اضغط زر المشاركة (⬆️) ← إضافة إلى الشاشة الرئيسية (Add to Home Screen)، ثم افتح تطبيق GoldBot من الشاشة الرئيسية لتفعيل الإشعارات.";
          if (btnEnable) btnEnable.disabled = true;
          return;
        }

        let reg = null;
        try {
          reg = await navigator.serviceWorker.register("/sw.js", { scope: "/" });
          await navigator.serviceWorker.ready;
        } catch (err) {
          statusEl.textContent = `❌ تعذر تسجيل Service Worker: ${err.message}`;
          return;
        }

        const updatePushState = async () => {
          const sub = await reg.pushManager.getSubscription();
          if (sub) {
            statusEl.textContent = `✅ الإشعارات المباشرة مفعّلة على هذا الجهاز! (الأجهزة المشتركة: ${Math.max(serverSubs, 1)})`;
            if (btnEnable) btnEnable.textContent = "✅ مفعّل على هذا الجهاز";
            if (btnDisable) btnDisable.style.display = "inline-block";
          } else {
            statusEl.textContent = `🔔 جاهز للتفعيل — اضغط الزر أدناه لتفعيل إشعارات Apple/Android المباشرة. (الأجهزة المشتركة حالياً: ${serverSubs})`;
            if (btnEnable) btnEnable.textContent = "🔔 تفعيل إشعارات هذا الجهاز";
            if (btnDisable) btnDisable.style.display = "none";
          }
        };
        await updatePushState();

        if (btnEnable && !btnEnable.dataset.bound) {
          btnEnable.dataset.bound = "1";
          btnEnable.addEventListener("click", async () => {
            if (out) { out.style.display = "block"; out.textContent = "⏳ جاري طلب إذن الإشعارات وتفعيل الجهاز..."; }
            try {
              const perm = await Notification.requestPermission();
              if (perm !== "granted") {
                if (out) out.textContent = "❌ تم رفض إذن الإشعارات — اسمح بالإشعارات لتطبيق GoldBot من إعدادات الآيفون.";
                return;
              }
              let sub = await reg.pushManager.getSubscription();
              if (!sub) {
                sub = await reg.pushManager.subscribe({
                  userVisibleOnly: true,
                  applicationServerKey: urlBase64ToUint8Array(serverKey),
                });
              }
              const r = await fetch("/api/push/subscribe", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify(sub.toJSON()),
              });
              const j = await r.json();
              if (j.subscribers_count !== undefined) serverSubs = j.subscribers_count;
              if (out) out.textContent = (j.ok ? "" : "❌ ") + (j.output || j.error || "");
              await updatePushState();
            } catch (err) {
              if (out) out.textContent = `❌ تعذر التفعيل: ${err.message}`;
            }
          });
        }

        if (btnDisable && !btnDisable.dataset.bound) {
          btnDisable.dataset.bound = "1";
          btnDisable.addEventListener("click", async () => {
            try {
              const sub = await reg.pushManager.getSubscription();
              if (sub) {
                await fetch("/api/push/unsubscribe", {
                  method: "POST",
                  headers: { "Content-Type": "application/json" },
                  body: JSON.stringify({ endpoint: sub.endpoint }),
                });
                await sub.unsubscribe();
              }
              serverSubs = Math.max(0, serverSubs - 1);
              if (out) { out.style.display = "block"; out.textContent = "🔕 تم إلغاء اشتراك هذا الجهاز."; }
              await updatePushState();
            } catch (err) {
              if (out) { out.style.display = "block"; out.textContent = `❌ خطأ: ${err.message}`; }
            }
          });
        }

        if (btnTest && !btnTest.dataset.bound) {
          btnTest.dataset.bound = "1";
          btnTest.addEventListener("click", async () => {
            if (out) { out.style.display = "block"; out.textContent = "⏳ جاري إرسال إشعار Apple/Web Push تجريبي..."; }
            try {
              const r = await fetch("/api/push/test", { method: "POST" });
              const j = await r.json();
              if (out) out.textContent = (j.ok ? "✅ " : "❌ ") + (j.output || j.error || "");
              await refreshAlerts();
            } catch (err) {
              if (out) out.textContent = `❌ خطأ: ${err.message}`;
            }
          });
        }
      };

      await setupWebPush();

      const btnSaveAlerts = document.getElementById("btnSaveAlerts");
      const btnTestAlert = document.getElementById("btnTestAlert");
      if (btnSaveAlerts && !btnSaveAlerts.dataset.bound) {
        btnSaveAlerts.dataset.bound = "1";
        btnSaveAlerts.addEventListener("click", async () => {
          const topic = (document.getElementById("alertTopic")?.value || "").trim();
          const enabled = Boolean(document.getElementById("alertEnabled")?.checked);
          if (out) { out.style.display = "block"; out.textContent = "⏳ جاري حفظ إعدادات التنبيهات..."; }
          try {
            const r = await fetch("/api/alerts", {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ topic, enabled }),
            });
            const j = await r.json();
            if (out) out.textContent = (j.ok ? "✅ " : "❌ ") + (j.output || j.error || "");
            await refreshAlerts();
          } catch (err) {
            if (out) out.textContent = `❌ خطأ: ${err.message}`;
          }
        });
      }
      if (btnTestAlert && !btnTestAlert.dataset.bound) {
        btnTestAlert.dataset.bound = "1";
        btnTestAlert.addEventListener("click", async () => {
          if (out) { out.style.display = "block"; out.textContent = "⏳ جاري إرسال تنبيه تجريبي..."; }
          try {
            const r = await fetch("/api/alerts/test", { method: "POST" });
            const j = await r.json();
            if (out) out.textContent = (j.ok ? "✅ " : "❌ ") + (j.output || j.error || "");
            await refreshAlerts();
          } catch (err) {
            if (out) out.textContent = `❌ خطأ: ${err.message}`;
          }
        });
      }

      if (!livePollTimer) {
        let pollTick = 0;
        let pollBusy = false;
        const runLiveTick = async (forceAlerts = false) => {
          if (pollBusy) return;
          if (document.visibilityState === "hidden") return;
          if (!vpsPanelAvailable || activeStrategyKey !== "live") return;
          pollBusy = true;
          try {
            liveStatus = await loadLiveStatus(true);
            renderLiveView(liveStatus);
            pollTick += 1;
            if (forceAlerts || pollTick % 5 === 0) {
              await refreshAlerts();
            }
          } catch (_) {
          } finally {
            pollBusy = false;
          }
        };
        livePollTimer = setInterval(() => {
          runLiveTick(false);
        }, 1000);
        document.addEventListener("visibilitychange", () => {
          if (document.visibilityState === "visible") {
            runLiveTick(true);
          }
        });
      }
    } catch (_) {
      // Static hosting (GitHub Pages) - keep VPS card hidden
    }
  }

  const isHttp = window.location.protocol !== "file:";
  Promise.all([loadData(isHttp), loadLiveStatus(isHttp)])
    .then(([data, live]) => {
      reportData = data;
      liveStatus = live;
      renderActiveView();
      detectVpsPanel();
    })
    .catch((err) => {
      document.getElementById("metaSubtitle").textContent = `خطأ في تحميل البيانات: ${err.message}`;
    });
})();
