#!/usr/bin/env python3
"""Deterministic Before/After benchmark comparator for zxyzx-device-boost.

Reads before.json and after.json produced by win-audit.ps1, android-audit.(sh|ps1),
or mac-audit.sh, checks measurement parity, computes exact numeric deltas, and
prints a Markdown comparison table (or JSON with --json).
"""
import argparse
import json
import re
import sys


def load_json(path):
    with open(path, "r", encoding="utf-8-sig") as f:
        return json.load(f)


def parse_ping_avg_ms(raw):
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
    val = float(m.group(1))
    return round(val * 1024.0, 1) if m.group(2).upper() == "G" else round(val, 1)


def fmt_val(v, unit=""):
    if v is None:
        return "N/A"
    if isinstance(v, float):
        s = f"{v:.2f}".rstrip("0").rstrip(".")
    else:
        s = str(v)
    return f"{s} {unit}".strip() if unit else s


def fmt_delta(b, a, unit="", lower_is_better=True):
    if not isinstance(b, (int, float)) or not isinstance(a, (int, float)):
        return "—"
    diff = a - b
    sign = "+" if diff > 0 else ""
    pct = f" ({sign}{(diff / b * 100):.1f}%)" if b != 0 else ""
    if abs(diff) < 1e-9:
        verdict = "无变化"
    elif (diff < 0 and lower_is_better) or (diff > 0 and not lower_is_better):
        verdict = "改善"
    else:
        verdict = "变差"
    d_str = f"{diff:.2f}".rstrip("0").rstrip(".")
    return f"{sign}{d_str}{(' ' + unit) if unit else ''}{pct} · {verdict}"


def compare_windows(b, a):
    bp, ap = (b.get("probes") or b), (a.get("probes") or a)
    bhw, ahw = bp.get("hardware_storage", {}).get("data") or {}, ap.get("hardware_storage", {}).get("data") or {}
    bnet, anet = bp.get("network", {}).get("data") or {}, ap.get("network", {}).get("data") or {}
    bbr, abr = bp.get("browsers", {}).get("data") or {}, ap.get("browsers", {}).get("data") or {}
    bst, ast = bp.get("startup_tasks", {}).get("data") or {}, ap.get("startup_tasks", {}).get("data") or {}
    bdsk, adsk = bp.get("storage_pagefile", {}).get("data") or {}, ap.get("storage_pagefile", {}).get("data") or {}

    def sum_browser_ws(br_data):
        if not isinstance(br_data, dict):
            return None
        vals = [v.get("total_ws_mb") for v in br_data.values() if isinstance(v, dict) and isinstance(v.get("total_ws_mb"), (int, float))]
        return round(sum(vals), 1) if vals else None

    def count_startup(st_data):
        if not isinstance(st_data, dict):
            return None
        total = 0
        found = False
        for k in ("run_keys", "startup_folders", "non_ms_tasks"):
            if isinstance(st_data.get(k), list):
                total += len(st_data[k])
                found = True
        return total if found else None

    rows = [
        ("内存占用率", bhw.get("ram_used_pct"), ahw.get("ram_used_pct"), "%", True),
        ("可用内存", bhw.get("ram_free_gb"), ahw.get("ram_free_gb"), "GB", False),
        ("活跃进程数", bhw.get("process_count"), ahw.get("process_count"), "个", True),
        ("7天 GPU 驱动错误", bhw.get("gpu_error_events_7d"), ahw.get("gpu_error_events_7d"), "次", True),
        ("网关 Ping 中位数", (bnet.get("ping_gateway") or {}).get("median_ms"), (anet.get("ping_gateway") or {}).get("median_ms"), "ms", True),
        ("外网 Ping 中位数", (bnet.get("ping_public") or {}).get("median_ms"), (anet.get("ping_public") or {}).get("median_ms"), "ms", True),
        ("DNS 解析中位数", (bnet.get("dns_latency_ms") or {}).get("median_ms"), (anet.get("dns_latency_ms") or {}).get("median_ms"), "ms", True),
        ("浏览器总内存 (WS)", sum_browser_ws(bbr), sum_browser_ws(abr), "MB", True),
        ("开机启动/非微软计划任务", count_startup(bst), count_startup(ast), "项", True),
        ("用户临时目录大小", bdsk.get("user_temp_mb"), adsk.get("user_temp_mb"), "MB", True),
    ]
    return rows


def compare_android(b, a):
    bdt, adt = b.get("device_thermal") or {}, a.get("device_thermal") or {}
    bmem, amem = b.get("memory") or {}, a.get("memory") or {}
    bnet, anet = b.get("network") or {}, a.get("network") or {}
    rows = [
        ("电池温度", bdt.get("battery_temp_c"), adt.get("battery_temp_c"), "°C", True),
        ("温控降频等级 (0=正常)", bdt.get("thermal_status"), adt.get("thermal_status"), "", True),
        ("可用内存 (MemAvailable)", bmem.get("mem_available_mb"), amem.get("mem_available_mb"), "MB", False),
        ("Swap 剩余", bmem.get("swap_free_mb"), amem.get("swap_free_mb"), "MB", False),
        ("公网 Ping 平均延迟", parse_ping_avg_ms(bnet.get("ping_public_raw")), parse_ping_avg_ms(anet.get("ping_public_raw")), "ms", True),
        ("已停用应用数", b.get("disabled_packages_cnt"), a.get("disabled_packages_cnt"), "个", True),
    ]
    return rows


def compare_mac(b, a):
    bc, ac = b.get("storage_caches_mb") or {}, a.get("storage_caches_mb") or {}
    rows = [
        ("Swap 已用空间", parse_swap_used_mb(b.get("swap_usage")), parse_swap_used_mb(a.get("swap_usage")), "MB", True),
        ("用户缓存 (~/Library/Caches)", bc.get("user_caches_mb"), ac.get("user_caches_mb"), "MB", True),
        ("Homebrew 缓存", bc.get("homebrew_cache_mb"), ac.get("homebrew_cache_mb"), "MB", True),
        ("公网 Ping 平均延迟", parse_ping_avg_ms(b.get("ping_public_raw")), parse_ping_avg_ms(a.get("ping_public_raw")), "ms", True),
    ]
    return rows


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    parser = argparse.ArgumentParser(description="Compare before.json and after.json audit benchmarks.")
    parser.add_argument("before", help="Path to before.json")
    parser.add_argument("after", help="Path to after.json")
    parser.add_argument("--json", action="store_true", help="Output structured JSON instead of Markdown")
    args = parser.parse_args()

    b, a = load_json(args.before), load_json(args.after)
    b_tool = (b.get("meta") or {}).get("tool", "")
    a_tool = (a.get("meta") or {}).get("tool", "")
    if not b_tool or b_tool != a_tool:
        print(f"ERROR: Platform mismatch or invalid audit JSON ({b_tool!r} vs {a_tool!r})", file=sys.stderr)
        sys.exit(2)

    warnings = []
    if (b.get("meta") or {}).get("scenario") != (a.get("meta") or {}).get("scenario"):
        warnings.append(f"测试场景不一致: before={(b.get('meta') or {}).get('scenario')} vs after={(a.get('meta') or {}).get('scenario')}")
    if (b.get("safety_stop") or {}).get("triggered") or (a.get("safety_stop") or {}).get("triggered") or (b.get("safety") or {}).get("safety_stop") or (a.get("safety") or {}).get("safety_stop"):
        warnings.append("检测到 Safety Stop 硬件/温控告警，请先排查硬件安全问题。")

    if "win-audit" in b_tool:
        rows = compare_windows(b, a)
    elif "android-audit" in b_tool:
        rows = compare_android(b, a)
    elif "mac-audit" in b_tool:
        rows = compare_mac(b, a)
    else:
        print(f"ERROR: Unsupported tool {b_tool!r}", file=sys.stderr)
        sys.exit(2)

    structured = []
    for name, bv, av, unit, lower_better in rows:
        structured.append({
            "metric": name,
            "before": bv,
            "after": av,
            "unit": unit,
            "delta_summary": fmt_delta(bv, av, unit, lower_better),
        })

    if args.json:
        print(json.dumps({"tool": b_tool, "warnings": warnings, "metrics": structured}, ensure_ascii=False, indent=2))
        return

    print(f"### 优化前后实测对比（{b_tool}）\n")
    for w in warnings:
        print(f"> [!] {w}\n")
    print("| 指标 | 优化前 (Before) | 优化后 (After) | 变化 / 结论 |")
    print("| :--- | :--- | :--- | :--- |")
    for name, bv, av, unit, lower_better in rows:
        print(f"| {name} | {fmt_val(bv, unit)} | {fmt_val(av, unit)} | {fmt_delta(bv, av, unit, lower_better)} |")


if __name__ == "__main__":
    main()
