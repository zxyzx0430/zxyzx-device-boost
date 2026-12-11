#!/usr/bin/env python3
"""zxyzx-device-boost v3.0 - Single-File Offline Visual HTML Report Generator.

Supports both:
  1. Audit-only mode:   python3 scripts/render-report.py before.json --out report.html
  2. Before/After mode: python3 scripts/render-report.py before.json after.json --out report.html

Works across Windows (win-audit), Android (android-audit), and macOS (mac-audit) with
zero external Python dependencies.
"""
import argparse
import html
import json
import re
import sys
from pathlib import Path


def load_json(path):
    with open(path, "r", encoding="utf-8-sig") as f:
        return json.load(f)


def parse_ping_avg(raw):
    if not isinstance(raw, str):
        return None
    m = re.search(r"=\s*[\d.]+/([\d.]+)/[\d.]+", raw)
    return round(float(m.group(1)), 2) if m else None


def parse_swap_used_mb(raw):
    if not isinstance(raw, str):
        return None
    m = re.search(r"used\s*=\s*([\d.]+)\s*([MG])", raw, re.IGNORECASE)
    if not m:
        return None
    v = float(m.group(1))
    return round(v * 1024.0, 1) if m.group(2).upper() == "G" else round(v, 1)


def score_and_findings(data):
    tool = (data.get("meta") or {}).get("tool", "")
    score = 100
    findings = []  # (level: red|yellow|green, title, detail)
    banners = []

    if (data.get("safety_stop") or {}).get("triggered") or (data.get("safety") or {}).get("safety_stop"):
        score -= 40
        alerts = (data.get("safety_stop") or {}).get("alerts") or (data.get("safety") or {}).get("alerts") or ["Hardware/thermal safety alert triggered"]
        banners.append(("red", "Safety Stop 触发：" + "；".join(str(x) for x in alerts)))

    if "win-audit" in tool:
        root = data.get("probes") or data
        hw = (root.get("hardware_storage") or {}).get("data") or {}
        net = (root.get("network") or {}).get("data") or {}
        br = (root.get("browsers") or {}).get("data") or {}
        dsk = (root.get("storage_pagefile") or {}).get("data") or {}

        if hw.get("ram_used_pct") and hw["ram_used_pct"] >= 80:
            score -= 15
            findings.append(("red", f"内存占用偏高 ({hw['ram_used_pct']}%)", "后台进程或浏览器占用过多内存，建议清理自启与浏览器缓存。"))
        elif hw.get("ram_used_pct") and hw["ram_used_pct"] >= 65:
            score -= 7
            findings.append(("yellow", f"内存占用中等偏高 ({hw['ram_used_pct']}%)", "可适度精简非必要后台驻留程序。"))
        else:
            findings.append(("green", f"内存余量健康 ({hw.get('ram_used_pct', 'N/A')}%)", "物理内存压力可控。"))

        if hw.get("fast_startup_warn"):
            score -= 8
            findings.append(("yellow", f"快速启动连续运行 {hw.get('uptime_hours')} 小时", "系统长期未完整冷重启，内核与驱动缓存易累积卡顿。"))

        for g in (hw.get("gpus_and_displays") or []):
            if g.get("stuck_at_60hz_warn"):
                score -= 10
                findings.append(("red", f"高刷屏被锁在 60Hz（面板支持 {g.get('max_refresh_hz')}Hz）", "在显示设置中调回最高刷新率可立刻获得最明显的流畅度提升。"))

        if net.get("fast_ethernet_100m_trap"):
            score -= 12
            findings.append(("red", "检测到有线网卡仅协商在 100Mbps", "请检查网线是否为超五类/六类（Cat5e/Cat6）及路由器千兆口。"))

        if net.get("vpn_proxy_detected"):
            banners.append(("yellow", "检测到代理或 VPN 虚拟网卡处于活动状态，网络延迟/Bufferbloat 指标仅供参考。"))

        bb = net.get("bufferbloat") or {}
        if bb.get("grade") in ("C", "D"):
            score -= 10
            findings.append(("red", f"负载延迟恶化严重 (Bufferbloat {bb.get('grade')} 级, +{bb.get('delta_public_ms')} ms)", "下载时延迟飙升，建议排查 Wi-Fi 5GHz 信道拥堵或路由器 SQM/QoS。"))

        for bk, bv in br.items():
            if isinstance(bv, dict) and bv.get("duplicate_adblock_warn"):
                score -= 6
                findings.append(("yellow", f"{bk.upper()} 检测到重复广告拦截扩展", "同时开启多个拦截器会显著拖慢页面渲染并增加内存占用。"))

        if (dsk.get("user_temp_mb") or 0) >= 1000:
            score -= 5
            findings.append(("yellow", f"用户临时文件较大 ({dsk.get('user_temp_mb')} MB)", "可通过 WIN-01 安全清理超过 24 小时的临时文件。"))

        for note in (data.get("admin_required_notes") or []):
            banners.append(("yellow", note))

    elif "android-audit" in tool:
        dt = data.get("device_thermal") or {}
        mem = data.get("memory") or {}
        temp = dt.get("battery_temp_c")
        if temp is not None and temp >= 42:
            score -= 18
            findings.append(("red", f"电池温度偏高 ({temp}°C)", "机身已接近温控降频区间，建议排查高耗电后台与 5G 弱信号搜索。"))
        elif temp is not None:
            findings.append(("green", f"电池温度正常 ({temp}°C)", "热状态良好。"))
        if (dt.get("thermal_status") or 0) >= 2:
            score -= 15
            findings.append(("red", f"系统正在温控降频 (thermal_status={dt.get('thermal_status')})", "CPU/GPU 频率受限，先降温再调优。"))
        if mem.get("mem_available_mb") is not None and mem["mem_available_mb"] < 1500:
            score -= 12
            findings.append(("yellow", f"可用内存偏低 ({mem['mem_available_mb']} MB)", "建议清理长期未用后台驻留应用并执行 ART 编译优化。"))

    elif "mac-audit" in tool:
        swap_mb = parse_swap_used_mb(data.get("swap_usage"))
        caches = data.get("storage_caches_mb") or {}
        if swap_mb is not None and swap_mb >= 2048:
            score -= 15
            findings.append(("red", f"Swap 交换空间偏高 ({swap_mb} MB)", "内存压力较大，建议精简常驻进程与登录项。"))
        else:
            findings.append(("green", f"Swap 占用可控 ({swap_mb if swap_mb is not None else 'N/A'} MB)", "统一内存状态良好。"))
        if (caches.get("user_caches_mb") or 0) >= 3000:
            score -= 8
            findings.append(("yellow", f"用户缓存较大 ({caches.get('user_caches_mb')} MB)", "可安全清理无用应用缓存与 Homebrew 旧包。"))

    score = max(0, min(100, int(round(score))))
    return score, findings, banners


def extract_metrics(data):
    tool = (data.get("meta") or {}).get("tool", "")
    if "win-audit" in tool:
        root = data.get("probes") or data
        hw = (root.get("hardware_storage") or {}).get("data") or {}
        net = (root.get("network") or {}).get("data") or {}
        br = (root.get("browsers") or {}).get("data") or {}
        st = (root.get("startup_tasks") or {}).get("data") or {}
        dsk = (root.get("storage_pagefile") or {}).get("data") or {}
        br_ws = sum(v.get("total_ws_mb", 0) for v in br.values() if isinstance(v, dict) and isinstance(v.get("total_ws_mb"), (int, float))) if isinstance(br, dict) else None
        st_cnt = sum(len(st.get(k) or []) for k in ("run_keys", "startup_folders", "non_ms_tasks")) if isinstance(st, dict) else None
        return [
            ("内存占用率", hw.get("ram_used_pct"), "%", True),
            ("可用内存", hw.get("ram_free_gb"), "GB", False),
            ("活跃进程数", hw.get("process_count"), "个", True),
            ("网关 Ping 中位数", (net.get("ping_gateway") or {}).get("median_ms"), "ms", True),
            ("外网 Ping 中位数", (net.get("ping_public") or {}).get("median_ms"), "ms", True),
            ("DNS 解析中位数", (net.get("dns_latency_ms") or {}).get("median_ms"), "ms", True),
            ("Bufferbloat 增量", (net.get("bufferbloat") or {}).get("delta_public_ms"), "ms", True),
            ("浏览器总内存 (WS)", round(br_ws, 1) if br_ws is not None else None, "MB", True),
            ("开机启动/计划任务", st_cnt, "项", True),
            ("用户临时文件", dsk.get("user_temp_mb"), "MB", True),
        ]
    if "android-audit" in tool:
        dt = data.get("device_thermal") or {}
        mem = data.get("memory") or {}
        net = data.get("network") or {}
        return [
            ("电池温度", dt.get("battery_temp_c"), "°C", True),
            ("温控降频等级", dt.get("thermal_status"), "", True),
            ("可用内存", mem.get("mem_available_mb"), "MB", False),
            ("Swap 剩余", mem.get("swap_free_mb"), "MB", False),
            ("公网 Ping 平均", parse_ping_avg(net.get("ping_public_raw")), "ms", True),
        ]
    if "mac-audit" in tool:
        c = data.get("storage_caches_mb") or {}
        return [
            ("Swap 已用空间", parse_swap_used_mb(data.get("swap_usage")), "MB", True),
            ("用户缓存", c.get("user_caches_mb"), "MB", True),
            ("Homebrew 缓存", c.get("homebrew_cache_mb"), "MB", True),
            ("公网 Ping 平均", parse_ping_avg(data.get("ping_public_raw")), "ms", True),
        ]
    return []


def render_html(before_data, after_data=None):
    tool = (before_data.get("meta") or {}).get("tool", "unknown")
    scenario = (before_data.get("meta") or {}).get("scenario", "balanced")
    ts = (before_data.get("meta") or {}).get("timestamp", "")
    b_score, b_findings, banners = score_and_findings(before_data)
    a_score = None
    if after_data:
        a_score, a_findings, a_banners = score_and_findings(after_data)
        findings = a_findings
        banners = banners + [x for x in a_banners if x not in banners]
    else:
        findings = b_findings

    b_metrics = extract_metrics(before_data)
    a_metrics = extract_metrics(after_data) if after_data else None

    rows_html = []
    for idx, (name, bv, unit, lower_better) in enumerate(b_metrics):
        b_disp = f"{bv} {unit}".strip() if bv is not None else "N/A"
        if a_metrics:
            av = a_metrics[idx][1]
            a_disp = f"{av} {unit}".strip() if av is not None else "N/A"
            badge = '<span class="badge neutral">无变化</span>'
            if isinstance(bv, (int, float)) and isinstance(av, (int, float)):
                diff = round(av - bv, 2)
                pct = f" ({'+' if diff > 0 else ''}{diff / bv * 100:.1f}%)" if bv != 0 else ""
                if abs(diff) >= 1e-6:
                    improved = (diff < 0 and lower_better) or (diff > 0 and not lower_better)
                    cls = "good" if improved else "bad"
                    lbl = "改善" if improved else "变差"
                    badge = f'<span class="badge {cls}">{"+" if diff > 0 else ""}{diff} {unit}{pct} · {lbl}</span>'
            rows_html.append(f"<tr><td>{html.escape(name)}</td><td>{html.escape(b_disp)}</td><td><strong>{html.escape(a_disp)}</strong></td><td>{badge}</td></tr>")
        else:
            rows_html.append(f"<tr><td>{html.escape(name)}</td><td><strong>{html.escape(b_disp)}</strong></td></tr>")

    banners_html = "".join(
        f'<div class="banner {lvl}">{html.escape(msg)}</div>' for lvl, msg in banners
    )
    findings_html = "".join(
        f'<div class="card {lvl}"><div class="card-title">{html.escape(t)}</div><div class="card-desc">{html.escape(d)}</div></div>'
        for lvl, t, d in findings
    )

    score_block = (
        f'<div class="score-box"><div class="score-label">优化前评分</div><div class="score-num">{b_score}</div></div>'
        f'<div class="score-arrow">→</div>'
        f'<div class="score-box highlight"><div class="score-label">优化后评分</div><div class="score-num">{a_score}</div></div>'
        if a_score is not None else
        f'<div class="score-box highlight"><div class="score-label">设备健康总分</div><div class="score-num">{b_score}</div></div>'
    )
    table_head = (
        "<tr><th>核心指标</th><th>优化前 (Before)</th><th>优化后 (After)</th><th>变化 / 结论</th></tr>"
        if a_metrics else
        "<tr><th>核心指标</th><th>当前实测值</th></tr>"
    )

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>zxyzx-device-boost 实测体检报告</title>
<style>
  :root {{ --bg:#0b0f17; --panel:#131a26; --border:#243045; --text:#e6edf7; --muted:#8fa2bf; --green:#22c55e; --yellow:#f59e0b; --red:#ef4444; --accent:#38bdf8; }}
  * {{ box-sizing:border-box; }}
  body {{ margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"PingFang SC","Microsoft YaHei",sans-serif; background:var(--bg); color:var(--text); line-height:1.55; padding:28px 18px; }}
  .wrap {{ max-width:980px; margin:0 auto; }}
  header {{ display:flex; flex-wrap:wrap; justify-content:space-between; align-items:center; gap:16px; border-bottom:1px solid var(--border); padding-bottom:20px; margin-bottom:22px; }}
  h1 {{ margin:0; font-size:24px; letter-spacing:-0.01em; }}
  .meta {{ color:var(--muted); font-size:13px; margin-top:4px; }}
  .scores {{ display:flex; align-items:center; gap:14px; }}
  .score-box {{ background:var(--panel); border:1px solid var(--border); border-radius:14px; padding:12px 20px; text-align:center; min-width:118px; }}
  .score-box.highlight {{ border-color:var(--accent); box-shadow:0 0 0 1px rgba(56,189,248,0.25); }}
  .score-label {{ font-size:12px; color:var(--muted); }}
  .score-num {{ font-size:34px; font-weight:700; color:var(--accent); }}
  .score-arrow {{ font-size:22px; color:var(--muted); }}
  .banner {{ padding:12px 16px; border-radius:10px; margin-bottom:14px; font-size:14px; border:1px solid; }}
  .banner.red {{ background:rgba(239,68,68,0.12); border-color:rgba(239,68,68,0.45); color:#fecaca; }}
  .banner.yellow {{ background:rgba(245,158,11,0.12); border-color:rgba(245,158,11,0.45); color:#fde68a; }}
  h2 {{ font-size:17px; margin:24px 0 12px; }}
  .grid {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(270px,1fr)); gap:12px; }}
  .card {{ background:var(--panel); border:1px solid var(--border); border-left:4px solid var(--muted); border-radius:12px; padding:14px 16px; }}
  .card.green {{ border-left-color:var(--green); }}
  .card.yellow {{ border-left-color:var(--yellow); }}
  .card.red {{ border-left-color:var(--red); }}
  .card-title {{ font-weight:600; font-size:14px; margin-bottom:4px; }}
  .card-desc {{ font-size:13px; color:var(--muted); }}
  table {{ width:100%; border-collapse:collapse; background:var(--panel); border:1px solid var(--border); border-radius:12px; overflow:hidden; font-size:14px; }}
  th,td {{ padding:12px 14px; text-align:left; border-bottom:1px solid var(--border); }}
  th {{ color:var(--muted); font-weight:600; font-size:13px; background:rgba(255,255,255,0.02); }}
  tr:last-child td {{ border-bottom:none; }}
  .badge {{ display:inline-block; padding:3px 9px; border-radius:999px; font-size:12px; font-weight:600; }}
  .badge.good {{ background:rgba(34,197,94,0.15); color:#86efac; }}
  .badge.bad {{ background:rgba(239,68,68,0.15); color:#fca5a5; }}
  .badge.neutral {{ background:rgba(148,163,184,0.15); color:#cbd5e1; }}
  footer {{ margin-top:26px; font-size:12px; color:var(--muted); text-align:center; }}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div>
      <h1>zxyzx-device-boost 实测体检与对比报告</h1>
      <div class="meta">引擎：{html.escape(tool)} · 场景：{html.escape(str(scenario))} · 时间：{html.escape(str(ts))}</div>
    </div>
    <div class="scores">{score_block}</div>
  </header>
  {banners_html}
  <h2>关键诊断结论</h2>
  <div class="grid">{findings_html}</div>
  <h2>量化实测指标</h2>
  <table>
    <thead>{table_head}</thead>
    <tbody>{''.join(rows_html)}</tbody>
  </table>
  <footer>Generated offline by zxyzx-device-boost v3.0 · 100% deterministic local measurement · Zero cloud upload</footer>
</div>
</body>
</html>"""


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    parser = argparse.ArgumentParser(description="Render offline visual HTML report from audit JSON(s).")
    parser.add_argument("before", help="Path to before.json")
    parser.add_argument("after", nargs="?", default=None, help="Optional path to after.json")
    parser.add_argument("--out", required=True, help="Output HTML file path")
    args = parser.parse_args()

    b = load_json(args.before)
    a = load_json(args.after) if args.after else None
    if a is not None:
        bt, at = (b.get("meta") or {}).get("tool"), (a.get("meta") or {}).get("tool")
        if bt != at:
            print(f"ERROR: Platform mismatch ({bt!r} vs {at!r})", file=sys.stderr)
            sys.exit(2)

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(render_html(b, a), encoding="utf-8")
    print(f"REPORT_WRITTEN: {out_path}")


if __name__ == "__main__":
    main()
