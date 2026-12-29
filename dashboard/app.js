(() => {
  const CHART_COLORS = ["#f59e0b", "#38bdf8", "#a78bfa", "#10b981"];
  const chartInstances = {};
  let reportData = null;
  let activeStrategyKey = "overview";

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

  function renderActiveView() {
    if (!reportData) return;
    renderMeta(reportData.meta);
    renderTabs(reportData.strategies);
    if (activeStrategyKey === "overview") {
      document.getElementById("overviewView").classList.add("active");
      document.getElementById("detailView").classList.remove("active");
      renderOverview(reportData);
    } else {
      const strat = reportData.strategies.find((s) => s.key === activeStrategyKey) || reportData.strategies[0];
      activeStrategyKey = strat.key;
      document.getElementById("overviewView").classList.remove("active");
      document.getElementById("detailView").classList.add("active");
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
        renderTabs(reportData.strategies);
        if (activeStrategyKey === "overview") {
          document.getElementById("overviewView").classList.add("active");
          document.getElementById("detailView").classList.remove("active");
          renderOverview(reportData);
        } else {
          document.getElementById("overviewView").classList.remove("active");
          document.getElementById("detailView").classList.add("active");
          const strat = reportData.strategies.find((s) => s.key === activeStrategyKey);
          renderDetail(strat);
        }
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
        reportData = await loadData(true);
        renderActiveView();
      } catch (err) {
        console.error("Refresh failed:", err);
      } finally {
        refreshBtn.disabled = false;
        refreshBtn.textContent = "🔄 تحديث";
      }
    });
  }

  loadData(false)
    .then((data) => {
      reportData = data;
      renderActiveView();
    })
    .catch((err) => {
      document.getElementById("metaSubtitle").textContent = `خطأ في تحميل البيانات: ${err.message}`;
    });
})();
