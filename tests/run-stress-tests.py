#!/usr/bin/env python3
"""
Stress, Sync & Edge-Case Test Suite for zxyzx-device-boost.
"""
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "scripts"
IS_WINDOWS = os.name == "nt"
BASH = shutil.which("bash")
POWERSHELL = shutil.which("powershell") or shutil.which("pwsh")


def bash_works():
    if not BASH:
        return False
    try:
        r = subprocess.run([BASH, "-c", "exit 0"], capture_output=True, timeout=10)
        return r.returncode == 0
    except Exception:
        return False


BASH_OK = bash_works()


def skip_bash(name):
    print(f"  [SKIP] {name}: no usable bash on this host")

FORBIDDEN_PATTERNS = [
    r"\bSet-ItemProperty\b",
    r"\bRemove-Item\b",
    r"\bStop-Service\b",
    r"\bDisable-ScheduledTask\b",
    r"\bsettings\s+put\b",
    r"\bpm\s+(clear|disable-user|uninstall)\b",
    r"\brm\s+-rf\b",
    r"\breg\s+(add|delete)\b",
]

def assert_true(cond, msg):
    if not cond:
        raise AssertionError(f"FAIL: {msg}")
    print(f"  [PASS] {msg}")

def test_static_safety():
    print("1. Static Read-Only Safety Audit")
    for name in ["win-audit.ps1", "android-audit.ps1", "android-audit.sh", "mac-audit.sh"]:
        text = (SCRIPTS / name).read_text(encoding="utf-8")
        for pat in FORBIDDEN_PATTERNS:
            m = re.search(pat, text, flags=re.IGNORECASE)
            assert_true(m is None, f"{name} contains zero matches for forbidden pattern {pat}")

def test_bash_syntax():
    print("2. Bash Syntax Validation (bash -n)")
    if not BASH_OK:
        skip_bash("bash syntax")
        return
    for name in ["android-audit.sh", "mac-audit.sh"]:
        r = subprocess.run([BASH, "-n", str(SCRIPTS / name)], capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(r.returncode == 0, f"{name} passes bash -n ({r.stderr.strip()})")

def test_docs_skill_sync():
    print("3. Skill <-> Prompt Sync & One-Click Copy Integrity")
    pairs = [
        ("skills/win-boost/SKILL.md", "windows/PROMPT.md", ["Safety Stop", "ExecutionPolicy Bypass", "win-audit.ps1", "win-apply.ps1", "win-plan.ps1", "win-verify.ps1"]),
        ("skills/android-boost/SKILL.md", "android/PROMPT.md", ["Safety Stop", "android-audit", "UAD-NG", "无线调试"]),
        ("skills/mac-boost/SKILL.md", "mac/PROMPT.md", ["Safety Stop", "mac-audit.sh", "rollback-mac-opt.sh"]),
    ]
    for skill_rel, prompt_rel, tokens in pairs:
        skill_txt = (ROOT / skill_rel).read_text(encoding="utf-8")
        prompt_txt = (ROOT / prompt_rel).read_text(encoding="utf-8")
        assert_true("````text" in prompt_txt, f"{prompt_rel} has 4-backtick one-click copy block")
        for tok in tokens:
            assert_true(tok in skill_txt and tok in prompt_txt, f"Both {skill_rel} and {prompt_rel} include '{tok}'")

def make_mock_adb(tmpdir: Path, script_body: str) -> dict:
    bin_dir = tmpdir / "bin"
    bin_dir.mkdir(exist_ok=True)
    adb_path = bin_dir / "adb"
    adb_path.write_text("#!/usr/bin/env bash\n" + script_body, encoding="utf-8")
    adb_path.chmod(adb_path.stat().st_mode | stat.S_IEXEC)
    env = os.environ.copy()
    env["PATH"] = f"{bin_dir}:{env['PATH']}"
    return env

def test_android_sh_edge_cases():
    print("4. android-audit.sh Edge-Case & Stress Scenarios")
    if not BASH_OK:
        skip_bash("android-audit.sh edge cases")
        return
    script = str(SCRIPTS / "android-audit.sh")

    env_no_adb = os.environ.copy()
    env_no_adb["PATH"] = "/usr/bin:/bin"
    if subprocess.run(["which", "adb"], env=env_no_adb, capture_output=True).returncode != 0:
        r = subprocess.run([BASH, script], env=env_no_adb, capture_output=True, text=True, encoding="utf-8", errors="replace")
        data = json.loads(r.stdout)
        assert_true(r.returncode == 1 and data["meta"]["status"] == "adb_not_found", "Handles missing adb cleanly")

    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)

        env = make_mock_adb(td_path, 'if [[ "$1" == "devices" ]]; then echo "List of devices attached"; echo ""; fi\n')
        r = subprocess.run([BASH, script], env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(r.returncode == 1 and json.loads(r.stdout)["meta"]["status"] == "no_ready_device", "Handles 0 devices cleanly")

        env = make_mock_adb(td_path, 'if [[ "$1" == "devices" ]]; then echo "List of devices attached"; echo "ABC123\tunauthorized"; fi\n')
        r = subprocess.run([BASH, script], env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(r.returncode == 1 and json.loads(r.stdout)["meta"]["status"] == "no_ready_device", "Rejects unauthorized device cleanly")

        env = make_mock_adb(td_path, 'if [[ "$1" == "devices" ]]; then echo "List of devices attached"; echo "DEV1\tdevice"; echo "DEV2\tdevice"; fi\n')
        r = subprocess.run([BASH, script], env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(r.returncode == 1 and json.loads(r.stdout)["meta"]["status"] == "multiple_devices", "Requires --serial when multiple devices connected")

        mock_hot = """
if [[ "$1" == "devices" ]]; then
  printf "List of devices attached\\nDEV1\\tdevice\\nDEV2\\tdevice\\n"
  exit 0
fi
if [[ "$1" == "-s" ]]; then shift 2; fi
if [[ "$1" == "shell" ]]; then shift; fi
case "$*" in
  *"ro.product.model"*) echo "Xiaomi 15" ;;
  *"ro.product.brand"*) echo "Xiaomi" ;;
  *"ro.build.version.release"*) echo "15" ;;
  *"ro.build.version.sdk"*) echo "35" ;;
  *"ro.board.platform"*) echo "sun" ;;
  *"dumpsys battery"*) printf "  level: 42\\n  temperature: 480\\n  health: 3\\n" ;;
  *"dumpsys thermalservice"*) echo "Thermal Status: 4" ;;
  *"/proc/meminfo"*) printf "MemTotal:       12288000 kB\\nMemAvailable:    2048000 kB\\nSwapTotal:       4096000 kB\\nSwapFree:        1024000 kB\\n" ;;
  *"deviceidle whitelist"*) printf "user,com.tencent.mm,10123\\nuser,com.unused.app,10234\\n" ;;
  *"window_animation_scale"*) echo "1.0" ;;
  *"transition_animation_scale"*) echo "1.0" ;;
  *"animator_duration_scale"*) echo "1.0" ;;
  *"df -h /data"*) echo "/dev/block/dm-5 256G 210G 46G 82% /data" ;;
  *"private_dns_mode"*) echo "opportunistic" ;;
  *"private_dns_specifier"*) echo "null" ;;
  *"pm list packages -d"*) printf "package:com.bloat.one\\npackage:com.bloat.two\\n" ;;
esac
"""
        env = make_mock_adb(td_path, mock_hot)
        out_file = td_path / "out.json"
        r = subprocess.run([BASH, script, "--serial", "DEV2", "--scenario", "gaming", "--skip-network", "--out", str(out_file)], env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(r.returncode == 0, "Multi-device with --serial exits 0")
        data = json.loads(r.stdout)
        assert_true(out_file.exists() and json.loads(out_file.read_text(encoding="utf-8"))["meta"]["serial"] == "DEV2", "Writes valid UTF-8 JSON to --out file")
        assert_true(data["safety_stop"]["triggered"] is True and len(data["safety_stop"]["alerts"]) == 3, "Triggers Safety Stop on 48C + abnormal health + thermal status 4")
        assert_true(data["device_thermal"]["disabled_packages_cnt"] == 2, "Counts previously disabled packages accurately")

def test_mac_sh_non_darwin():
    print("5. mac-audit.sh Non-Darwin Guardrail Test")
    if not BASH_OK:
        skip_bash("mac-audit.sh guardrail")
        return
    r = subprocess.run([BASH, str(SCRIPTS / "mac-audit.sh")], capture_output=True, text=True, encoding="utf-8", errors="replace")
    assert_true(r.returncode == 1 and json.loads(r.stdout)["meta"]["status"] == "unsupported_os", "Rejects non-macOS host cleanly")


def test_ps1_pure_ascii():
    print("6. PowerShell 5.1 Pure-ASCII Encoding Guardrail")
    for ps1 in sorted((ROOT / "scripts").glob("*.ps1")):
        bad = [b for b in ps1.read_bytes() if b > 127]
        assert_true(len(bad) == 0, f"{ps1.name} is 100% pure ASCII (PS 5.1 locale-safe; non-ASCII={len(bad)})")


def test_compare_audit():
    print("7. Before/After Benchmark Comparator (compare-audit.py)")
    comp = ROOT / "scripts" / "compare-audit.py"
    def run_c(args):
        return subprocess.run(args, capture_output=True, text=True, encoding="utf-8", errors="replace")

    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        wb = {
            "meta": {"tool": "zxyzx-device-boost/win-audit", "scenario": "balanced", "schema_version": "3.2"},
            "safety_stop": {"triggered": False, "alerts": []},
            "hardware_storage": {"data": {
                "ram_used_pct": 72.0, "ram_free_gb": 4.5, "process_count": 210, "gpu_error_events_7d": 2,
                "logical_disks": [
                    {"drive": "C:", "free_gb": 9.2, "free_pct": 7.7},
                    {"drive": "D:", "free_gb": 29.8, "free_pct": 17.2},
                ],
                "commit": {"free_gb": 1.5, "free_pct": 6.2},
                "battery_health": {"present": True, "wear_pct": 12.0},
            }},
            "network": {"data": {
                "ping_gateway": {"median_ms": 4.0}, "ping_public": {"median_ms": 28.0},
                "dns_latency_ms": {"median": 45.0},
                "bufferbloat": {"delta_public_ms": 80.0, "confidence": "high"},
                "wifi": {"signal_pct": 80, "rx_mbps": 144.4, "band": "2.4GHz"},
            }},
            "browsers": {"data": {
                "chrome": {"total_ws_mb": 2400.0, "caches_mb": {"Default_Cache": 300.0, "Default_CodeCache": 50.0}},
                "edge": {"total_ws_mb": 500.0, "caches_mb": {"Default_Cache": 100.0}},
                "webview2": {"process_count": 30, "total_ws_mb": 300.0},
            }},
            "startup_tasks": {"data": {
                "registry_run_count": 3, "registry_run_items": [1, 2, 3],
                "startup_folder_count": 1, "startup_folders": [1],
                "third_party_tasks_count": 2, "third_party_tasks": [1, 2],
            }},
            "storage_pagefile": {"data": {
                "user_temp_mb": 1800.0, "user_temp_reclaimable_mb": 600.0,
                "pagefiles": [{"name": "D:\\pagefile.sys", "allocated_base_mb": 8192, "current_usage_mb": 5000}],
            }},
        }
        wa = {
            "meta": {"tool": "zxyzx-device-boost/win-audit", "scenario": "balanced", "schema_version": "3.2"},
            "safety_stop": {"triggered": False, "alerts": []},
            "hardware_storage": {"data": {
                "ram_used_pct": 58.0, "ram_free_gb": 6.7, "process_count": 170, "gpu_error_events_7d": 0,
                "logical_disks": [
                    {"drive": "C:", "free_gb": 12.0, "free_pct": 15.5},
                    {"drive": "D:", "free_gb": 33.0, "free_pct": 19.0},
                ],
                "commit": {"free_gb": 5.0, "free_pct": 20.5},
                "battery_health": {"present": True, "wear_pct": 12.0},
            }},
            "network": {"data": {
                "ping_gateway": {"median_ms": 2.0}, "ping_public": {"median_ms": 21.0},
                "dns_latency_ms": {"median": 18.0},
                "bufferbloat": {"delta_public_ms": 20.0, "confidence": "high"},
                "wifi": {"signal_pct": 90, "rx_mbps": 866.0, "band": "5GHz"},
            }},
            "browsers": {"data": {
                "chrome": {"total_ws_mb": 1500.0, "caches_mb": {"Default_Cache": 40.0, "Default_CodeCache": 10.0}},
                "edge": {"total_ws_mb": 200.0, "caches_mb": {"Default_Cache": 10.0}},
                "webview2": {"process_count": 12, "total_ws_mb": 150.0},
            }},
            "startup_tasks": {"data": {
                "registry_run_count": 1, "registry_run_items": [1],
                "startup_folder_count": 0, "startup_folders": [],
                "third_party_tasks_count": 1, "third_party_tasks": [1],
            }},
            "storage_pagefile": {"data": {
                "user_temp_mb": 500.0, "user_temp_reclaimable_mb": 20.0,
                "pagefiles": [{"name": "D:\\pagefile.sys", "allocated_base_mb": 16384, "current_usage_mb": 3000}],
            }},
        }
        (td / "wb.json").write_text(json.dumps(wb), encoding="utf-8")
        (td / "wa.json").write_text(json.dumps(wa), encoding="utf-8")
        r = run_c([sys.executable, str(comp), str(td / "wb.json"), str(td / "wa.json")])
        assert_true(r.returncode == 0 and "改善" in r.stdout and "| 指标 |" in r.stdout, "Windows before/after Markdown table renders cleanly")

        rj = run_c([sys.executable, str(comp), str(td / "wb.json"), str(td / "wa.json"), "--json"])
        dj = json.loads(rj.stdout)
        assert_true(rj.returncode == 0 and len(dj["metrics"]) == 26, "Windows --json mode returns all 26 metrics")
        metric_map = {m["metric"]: m for m in dj["metrics"]}
        assert_true(metric_map["DNS 解析中位数"]["before"] == 45.0, "DNS median uses the real 'median' field")
        assert_true(metric_map["HKCU/HKLM Run 启动项"]["before"] == 3, "Startup Run count uses registry_run_count")
        assert_true(metric_map["临时目录可回收 (24h+)"]["after"] == 20.0, "Temp reclaimable metric is present")
        assert_true(metric_map["C 盘剩余空间"]["delta_summary"].endswith("改善"), "C: free space improvement is classified correctly")

        ab = {"meta": {"tool": "zxyzx-device-boost/android-audit", "scenario": "balanced"}, "device_thermal": {"battery_temp_c": 41.5, "thermal_status": 2}, "memory": {"mem_available_mb": 1800, "swap_free_mb": 500}, "network": {"ping_public_raw": "rtt min/avg/max/mdev = 20.0/32.0/45.0/5.0 ms"}, "disabled_packages_cnt": 0}
        aa = {"meta": {"tool": "zxyzx-device-boost/android-audit", "scenario": "balanced"}, "device_thermal": {"battery_temp_c": 36.0, "thermal_status": 0}, "memory": {"mem_available_mb": 2600, "swap_free_mb": 900}, "network": {"ping_public_raw": "rtt min/avg/max/mdev = 18.0/24.0/30.0/3.0 ms"}, "disabled_packages_cnt": 5}
        (td / "ab.json").write_text(json.dumps(ab), encoding="utf-8")
        (td / "aa.json").write_text(json.dumps(aa), encoding="utf-8")
        ra = run_c([sys.executable, str(comp), str(td / "ab.json"), str(td / "aa.json")])
        assert_true(ra.returncode == 0 and "电池温度" in ra.stdout and "改善" in ra.stdout, "Android before/after comparison renders cleanly")

        mb = {"meta": {"tool": "zxyzx-device-boost/mac-audit", "scenario": "balanced"}, "swap_usage": "total = 4096.00M  used = 2.00G  free = 2048.00M", "storage_caches_mb": {"user_caches_mb": 4200.0, "homebrew_cache_mb": 1800.0}, "ping_public_raw": "round-trip min/avg/max/stddev = 15.0/25.0/35.0/4.0 ms"}
        ma = {"meta": {"tool": "zxyzx-device-boost/mac-audit", "scenario": "balanced"}, "swap_usage": "total = 2048.00M  used = 512.00M  free = 1536.00M", "storage_caches_mb": {"user_caches_mb": 1200.0, "homebrew_cache_mb": 120.0}, "ping_public_raw": "round-trip min/avg/max/stddev = 14.0/19.0/24.0/2.0 ms"}
        (td / "mb.json").write_text(json.dumps(mb), encoding="utf-8")
        (td / "ma.json").write_text(json.dumps(ma), encoding="utf-8")
        rm = run_c([sys.executable, str(comp), str(td / "mb.json"), str(td / "ma.json")])
        assert_true(rm.returncode == 0 and "Swap 已用空间" in rm.stdout and "改善" in rm.stdout, "macOS before/after comparison renders cleanly")

        rx = run_c([sys.executable, str(comp), str(td / "wb.json"), str(td / "ab.json")])
        assert_true(rx.returncode == 2, "Rejects cross-platform JSON mismatch with exit code 2")



def test_v3_android_apply_and_rollback():
    print("8. v3.0 android-apply.sh Whitelist, Core-Package Guard, DNS Watchdog & Rollback")
    if not BASH_OK:
        skip_bash("android-apply.sh")
        return
    script = ROOT / "scripts" / "android-apply.sh"
    r_syn = subprocess.run([BASH, "-n", str(script)], capture_output=True, text=True, encoding="utf-8", errors="replace")
    assert_true(r_syn.returncode == 0, "android-apply.sh passes bash -n")

    r_list = subprocess.run([BASH, str(script), "--list-actions"], capture_output=True, text=True, encoding="utf-8", errors="replace")
    j_list = json.loads(r_list.stdout)
    assert_true(r_list.returncode == 0 and len(j_list["actions"]) == 5, "android-apply.sh --list-actions returns 5 whitelisted actions")

    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        fake_bin = td / "bin"
        fake_bin.mkdir()
        log_file = td / "adb.log"
        adb_mock = fake_bin / "adb"
        adb_mock.write_text(f"""#!/usr/bin/env bash
echo "$@" >> "{log_file}"
cmd="$*"
if [[ "$cmd" == *"settings get global window_animation_scale"* ]]; then echo "1.0"; exit 0; fi
if [[ "$cmd" == *"settings get global transition_animation_scale"* ]]; then echo "1.0"; exit 0; fi
if [[ "$cmd" == *"settings get global animator_duration_scale"* ]]; then echo "1.0"; exit 0; fi
if [[ "$cmd" == *"settings get global private_dns_mode"* ]]; then echo "opportunistic"; exit 0; fi
if [[ "$cmd" == *"settings get global private_dns_specifier"* ]]; then echo "null"; exit 0; fi
if [[ "$cmd" == *"ping -c 2 -W 2 223.5.5.5"* ]]; then
  if [[ "${{MOCK_PING_FAIL:-0}}" == "1" ]]; then exit 1; else echo "64 bytes from 223.5.5.5: icmp_seq=1 ttl=54 time=21.0 ms"; exit 0; fi
fi
exit 0
""", encoding="utf-8")
        adb_mock.chmod(0o755)
        env = os.environ.copy()
        env["PATH"] = f"{fake_bin}:{env['PATH']}"

        # Test apply + core package blocklist (WeChat & SystemUI must be blocked, bloat allowed)
        bdir = td / "bk1"
        r1 = subprocess.run(
            [BASH, str(script), "--actions", "AND-01,AND-04", "--packages", "com.tencent.mm,com.android.systemui,com.bloat.demo", "--backup-dir", str(bdir)],
            capture_output=True, text=True, encoding="utf-8", errors="replace", env=env
        )
        j1 = json.loads(r1.stdout)
        statuses = {(x.get("id"), x.get("package")): x.get("status") for x in j1["results"]}
        assert_true(statuses.get(("AND-04", "com.tencent.mm")) == "blocked_core_package", "Blocks disabling WeChat (com.tencent.mm)")
        assert_true(statuses.get(("AND-04", "com.android.systemui")) == "blocked_core_package", "Blocks disabling SystemUI")
        assert_true(statuses.get(("AND-04", "com.bloat.demo")) == "applied", "Allows disabling user-approved non-core package")
        assert_true((bdir / "rollback-manifest.json").exists(), "Writes rollback-manifest.json on apply")

        # Test DNS watchdog auto-rollback when ping fails
        env_fail = env.copy()
        env_fail["MOCK_PING_FAIL"] = "1"
        bdir2 = td / "bk2"
        r2 = subprocess.run(
            [BASH, str(script), "--actions", "AND-05", "--dns-mode", "hostname", "--dns-host", "bad.dns.test", "--backup-dir", str(bdir2)],
            capture_output=True, text=True, encoding="utf-8", errors="replace", env=env_fail
        )
        j2 = json.loads(r2.stdout)
        assert_true(j2["results"][0]["status"] == "rolled_back_auto", "Private DNS triggers instant auto-rollback when ping fails")

        # Test rollback mode
        r3 = subprocess.run(
            [BASH, str(script), "--rollback", str(bdir / "rollback-manifest.json")],
            capture_output=True, text=True, encoding="utf-8", errors="replace", env=env
        )
        j3 = json.loads(r3.stdout)
        assert_true(r3.returncode == 0 and j3["mode"] == "rollback" and any(x.get("package") == "com.bloat.demo" for x in j3["restored"]), "Rollback restores animation scales and re-enables disabled packages")


def test_v3_render_report_html():
    print("9. v3.0 Offline Visual HTML Report Generator (render-report.py)")
    rr = ROOT / "scripts" / "render-report.py"
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        wb = {
            "meta": {"tool": "zxyzx-device-boost/win-audit", "scenario": "balanced", "timestamp": "2026-12-11T10:00:00+08:00", "schema_version": "3.2"},
            "safety_stop": {"triggered": False, "alerts": []},
            "hardware_storage": {"data": {
                "ram_used_pct": 82.0, "ram_free_gb": 2.9, "process_count": 230, "fast_startup_warn": True, "uptime_hours": 240.0,
                "logical_disks": [{"drive": "C:", "free_gb": 8.0, "free_pct": 6.7}, {"drive": "D:", "free_gb": 29.0, "free_pct": 17.0}],
                "commit": {"free_gb": 0.8, "free_pct": 3.3},
                "battery_health": {"present": True, "wear_pct": 22.0},
                "gpus_and_displays": [{"name": "RTX", "current_refresh_hz": 60, "max_refresh_hz": 165, "stuck_at_60hz_warn": True}],
            }},
            "network": {"data": {
                "vpn_proxy_detected": True, "ping_gateway": {"median_ms": 5.0}, "ping_public": {"median_ms": 31.0},
                "dns_latency_ms": {"median": 48.0},
                "bufferbloat": {"delta_public_ms": 62.0, "grade": "C", "confidence": "high"},
                "wifi": {"signal_pct": 78, "rx_mbps": 144.4, "band": "2.4GHz"},
            }},
            "browsers": {"data": {
                "chrome": {"total_ws_mb": 2650.0, "caches_mb": {"Default_Cache": 400.0}, "duplicate_adblock_warn": True},
                "webview2": {"total_ws_mb": 900.0},
            }},
            "startup_tasks": {"data": {
                "registry_run_count": 8, "registry_run_items": [1, 2, 3, 4, 5, 6, 7, 8],
                "startup_folder_count": 5, "startup_folders": [1, 2, 3, 4, 5],
                "third_party_tasks_count": 28, "third_party_tasks": [1] * 28,
            }},
            "storage_pagefile": {"data": {
                "user_temp_mb": 1950.0, "user_temp_reclaimable_mb": 30.0,
                "pagefile_reboot_required": True,
                "pagefiles": [{"name": "D:\\pagefile.sys", "allocated_base_mb": 8192, "current_usage_mb": 7000}],
            }},
        }
        wa = {
            "meta": {"tool": "zxyzx-device-boost/win-audit", "scenario": "balanced", "timestamp": "2026-12-11T10:25:00+08:00", "schema_version": "3.2"},
            "safety_stop": {"triggered": False, "alerts": []},
            "hardware_storage": {"data": {
                "ram_used_pct": 54.0, "ram_free_gb": 7.4, "process_count": 168, "fast_startup_warn": False, "uptime_hours": 0.4,
                "logical_disks": [{"drive": "C:", "free_gb": 13.0, "free_pct": 12.0}, {"drive": "D:", "free_gb": 33.0, "free_pct": 19.0}],
                "commit": {"free_gb": 5.0, "free_pct": 20.5},
                "battery_health": {"present": True, "wear_pct": 22.0},
                "gpus_and_displays": [{"name": "RTX", "current_refresh_hz": 165, "max_refresh_hz": 165, "stuck_at_60hz_warn": False}],
            }},
            "network": {"data": {
                "vpn_proxy_detected": False, "ping_gateway": {"median_ms": 1.8}, "ping_public": {"median_ms": 20.5},
                "dns_latency_ms": {"median": 14.0},
                "bufferbloat": {"delta_public_ms": 11.0, "grade": "A", "confidence": "high"},
                "wifi": {"signal_pct": 88, "rx_mbps": 866.0, "band": "5GHz"},
            }},
            "browsers": {"data": {
                "chrome": {"total_ws_mb": 1320.0, "caches_mb": {"Default_Cache": 40.0}, "duplicate_adblock_warn": False},
                "webview2": {"total_ws_mb": 300.0},
            }},
            "startup_tasks": {"data": {
                "registry_run_count": 1, "registry_run_items": [1],
                "startup_folder_count": 0, "startup_folders": [],
                "third_party_tasks_count": 1, "third_party_tasks": [1],
            }},
            "storage_pagefile": {"data": {
                "user_temp_mb": 300.0, "user_temp_reclaimable_mb": 5.0,
                "pagefile_reboot_required": False,
                "pagefiles": [{"name": "D:\\pagefile.sys", "allocated_base_mb": 16384, "current_usage_mb": 3000}],
            }},
        }
        (td / "b.json").write_text(json.dumps(wb), encoding="utf-8")
        (td / "a.json").write_text(json.dumps(wa), encoding="utf-8")
        out_audit = td / "audit.html"
        out_cmp = td / "cmp.html"
        r1 = subprocess.run([sys.executable, str(rr), str(td / "b.json"), "--out", str(out_audit)], capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(r1.returncode == 0 and out_audit.exists() and "设备健康总分" in out_audit.read_text(encoding="utf-8"), "Renders audit-only offline HTML report cleanly")
        r2 = subprocess.run([sys.executable, str(rr), str(td / "b.json"), str(td / "a.json"), "--out", str(out_cmp)], capture_output=True, text=True, encoding="utf-8", errors="replace")
        html_cmp = out_cmp.read_text(encoding="utf-8")
        assert_true(r2.returncode == 0 and "优化前评分" in html_cmp and "优化后评分" in html_cmp and "改善" in html_cmp, "Renders Before/After visual HTML report cleanly")
        for token in ("C 盘剩余空间", "提交内存剩余", "非微软计划任务", "临时目录可回收 (24h+)"):
            assert_true(token in html_cmp, f"HTML report includes v3.2 metric: {token}")


def test_v31_mac_apply_and_rollback():
    print("10. v3.1 mac-apply.sh Whitelist, Path-Traversal Guard & Rollback")
    if not BASH_OK:
        skip_bash("mac-apply.sh")
        return
    script = ROOT / "scripts" / "mac-apply.sh"
    r_syn = subprocess.run([BASH, "-n", str(script)], capture_output=True, text=True, encoding="utf-8", errors="replace")
    assert_true(r_syn.returncode == 0, "mac-apply.sh passes bash -n")

    r_list = subprocess.run([BASH, str(script), "--list-actions"], capture_output=True, text=True, encoding="utf-8", errors="replace")
    jl = json.loads(r_list.stdout)
    assert_true(r_list.returncode == 0 and len(jl["actions"]) == 4, "mac-apply.sh --list-actions returns 4 whitelisted actions")

    r_os = subprocess.run([BASH, str(script), "--actions", "MAC-02"], capture_output=True, text=True, encoding="utf-8", errors="replace")
    assert_true(r_os.returncode != 0 and "unsupported_os" in r_os.stdout, "mac-apply.sh rejects non-Darwin host cleanly")

    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        fake_home = td / "home"
        la_dir = fake_home / "Library" / "LaunchAgents"
        la_dir.mkdir(parents=True)
        plist = la_dir / "com.demo.bloat.plist"
        plist.write_text("<plist></plist>", encoding="utf-8")
        bdir = td / "macbk"
        env = os.environ.copy()
        env["HOME"] = str(fake_home)
        env["MOCK_MAC_DARWIN"] = "1"

        r1 = subprocess.run(
            [BASH, str(script), "--actions", "MAC-02,MAC-04", "--launch-agents", "../evil.plist,com.demo.bloat.plist", "--backup-dir", str(bdir)],
            capture_output=True, text=True, encoding="utf-8", errors="replace", env=env
        )
        j1 = json.loads(r1.stdout)
        st = {(x.get("id"), x.get("agent")): x.get("status") for x in j1["results"]}
        assert_true(st.get(("MAC-04", "../evil.plist")) == "rejected_must_be_user_plist_basename", "Rejects path traversal in LaunchAgent name")
        assert_true(st.get(("MAC-04", "com.demo.bloat.plist")) == "applied" and not plist.exists(), "Disables user-approved LaunchAgent and moves backup")

        r2 = subprocess.run([BASH, str(script), "--rollback", str(bdir / "rollback-manifest.json")], capture_output=True, text=True, encoding="utf-8", errors="replace", env=env)
        j2 = json.loads(r2.stdout)
        assert_true(r2.returncode == 0 and j2["mode"] == "rollback" and plist.exists(), "mac-apply.sh --rollback restores disabled LaunchAgent plist")


def test_v31_tier4_and_skill_integrity():
    print("11. v3.1 Android 4-Tier Sentinel Ruleset, Skill Frontmatter & Cross-IDE Installers")
    tf = ROOT / "references" / "android-protected-tiers.json"
    td_obj = json.loads(tf.read_text(encoding="utf-8"))
    exact = set(td_obj["tier4_hard_blocked_exact"])
    for must_block in ("com.miui.home", "com.sec.android.app.launcher", "com.android.packageinstaller", "com.tencent.mm", "com.eg.android.AlipayGphone"):
        assert_true(must_block in exact, f"Tier-4 ruleset protects {must_block}")

    # Verify all .ps1 files in repo root + scripts/ are 100% pure ASCII
    for ps1 in sorted(list((ROOT / "scripts").glob("*.ps1")) + list(ROOT.glob("*.ps1"))):
        bad = [b for b in ps1.read_bytes() if b > 127]
        assert_true(len(bad) == 0, f"{ps1.name} is 100% pure ASCII")

    # Verify SKILL.md frontmatter & zero broken script references
    for sk_dir in sorted((ROOT / "skills").iterdir()):
        if not sk_dir.is_dir():
            continue
        sk_md = (sk_dir / "SKILL.md").read_text(encoding="utf-8")
        assert_true(sk_md.startswith("---"), f"{sk_dir.name}/SKILL.md has YAML frontmatter")
        assert_true(f"name: {sk_dir.name}" in sk_md, f"{sk_dir.name}/SKILL.md frontmatter name matches directory")
        for ref in set(re.findall(r"scripts/[a-zA-Z0-9_.-]+\.(?:ps1|sh|py)", sk_md)):
            assert_true((ROOT / ref).exists(), f"{sk_dir.name}/SKILL.md referenced file exists: {ref}")

    # Verify install-skills.sh --dry-run (bash hosts only)
    if BASH_OK:
        ri = subprocess.run([BASH, str(ROOT / "install-skills.sh"), "--dry-run"], capture_output=True, text=True, encoding="utf-8", errors="replace")
        assert_true(ri.returncode == 0 and "win-boost" in ri.stdout and "android-boost" in ri.stdout and "mac-boost" in ri.stdout, "install-skills.sh --dry-run lists all 3 skills")
    else:
        skip_bash("install-skills.sh --dry-run")

def test_win_apply_powershell():
    print("12. Windows win-apply / win-verify / win-plan Live Tests")
    if not IS_WINDOWS or not POWERSHELL:
        print("  [SKIP] Windows PowerShell live tests (requires Windows + powershell)")
        return

    apply_ps1 = str(SCRIPTS / "win-apply.ps1")
    verify_ps1 = str(SCRIPTS / "win-verify.ps1")
    plan_ps1 = str(SCRIPTS / "win-plan.ps1")

    def run_ps(script, args, env=None):
        return subprocess.run([POWERSHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script] + args,
                              capture_output=True, text=True, encoding="utf-8", errors="replace", env=env)

    # Action catalog
    r = run_ps(apply_ps1, ["-ListActions"])
    catalog = json.loads(r.stdout)
    assert_true(r.returncode == 0 and len(catalog["actions"]) == 9, "win-apply -ListActions returns 9 actions")
    assert_true(catalog["version"] == "3.2.0", "win-apply reports version 3.2.0")

    # Comma-separated ActionIds must bind as separate actions (the v3.0 CI bug).
    r = run_ps(apply_ps1, ["-ActionIds", "WIN-01,WIN-03", "-DryRun"])
    dry = json.loads(r.stdout)
    assert_true(r.returncode == 0 and len(dry["results"]) == 2, "Comma-separated -ActionIds binds to two actions")
    assert_true([x["id"] for x in dry["results"]] == ["WIN-01", "WIN-03"], "Dry-run preserves requested action order")

    with tempfile.TemporaryDirectory(dir=ROOT / "tests") as td_raw:
        td = Path(td_raw)
        bk = td / "backup"
        run_key = r"HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
        test_name = "ZZBoostTest"

        def set_run_value(value):
            return subprocess.run(
                [POWERSHELL, "-NoProfile", "-Command",
                 f"Set-ItemProperty -LiteralPath '{run_key}' -Name '{test_name}' -Value '{value}'"],
                capture_output=True, text=True, encoding="utf-8", errors="replace")

        def get_run_value():
            r = subprocess.run(
                [POWERSHELL, "-NoProfile", "-Command",
                 f"$v = Get-ItemProperty -LiteralPath '{run_key}' -Name '{test_name}' -ErrorAction SilentlyContinue; if ($null -eq $v) {{ '' }} else {{ $v.{test_name} }}"],
                capture_output=True, text=True, encoding="utf-8", errors="replace")
            return r.stdout.strip()

        def clear_run_value():
            subprocess.run(
                [POWERSHELL, "-NoProfile", "-Command",
                 f"Remove-ItemProperty -LiteralPath '{run_key}' -Name '{test_name}' -ErrorAction SilentlyContinue"],
                capture_output=True, text=True, encoding="utf-8", errors="replace")

        clear_run_value()
        set_run_value("cmd /c exit 0")
        assert_true(get_run_value() == "cmd /c exit 0", "Seeded HKCU Run test value")

        r = run_ps(apply_ps1, ["-ActionIds", "WIN-05", "-StartupNames", test_name, "-BackupDir", str(bk), "-SkipRestorePoint"])
        applied = json.loads(r.stdout)
        assert_true(r.returncode == 0 and applied["results"][0]["status"] == "applied", "WIN-05 applies to the named Run value")
        assert_true(get_run_value() == "", "WIN-05 removes the Run value")
        assert_true((bk / "latest-rollback-manifest.json").exists(), "WIN-05 writes latest-rollback-manifest.json")

        r = run_ps(verify_ps1, ["-Manifest", str(bk / "latest-rollback-manifest.json"), "-Mode", "applied"])
        assert_true(r.returncode == 0, "win-verify -Mode applied accepts the WIN-05 post-state")

        r = run_ps(apply_ps1, ["-Rollback", str(bk / "latest-rollback-manifest.json")])
        assert_true(r.returncode == 0 and json.loads(r.stdout)["mode"] == "rollback", "win-apply -Rollback restores WIN-05")
        assert_true(get_run_value() == "cmd /c exit 0", "Rollback restores the original Run value")

        r = run_ps(verify_ps1, ["-Manifest", str(bk / "latest-rollback-manifest.json"), "-Mode", "rollback"])
        assert_true(r.returncode == 0, "win-verify -Mode rollback accepts the restored state")
        clear_run_value()

        # Unique manifests: repeated runs must not overwrite each other.
        run_ps(apply_ps1, ["-ActionIds", "WIN-03", "-BackupDir", str(bk), "-SkipRestorePoint"])
        run_ps(apply_ps1, ["-ActionIds", "WIN-03", "-BackupDir", str(bk), "-SkipRestorePoint"])
        manifests = sorted(bk.glob("rollback-manifest-*.json"))
        assert_true(len(manifests) >= 3, "Each apply run writes a unique timestamped manifest")

        # WIN-01 must not traverse a junction out of %TEMP%.
        temp_root = td / "fake-temp"
        outside = td / "outside"
        temp_root.mkdir()
        outside.mkdir()
        old_file = temp_root / "old.tmp"
        keep_file = outside / "keep.tmp"
        old_file.write_text("old", encoding="utf-8")
        keep_file.write_text("keep", encoding="utf-8")
        old_ts = 1700000000
        os.utime(old_file, (old_ts, old_ts))
        os.utime(keep_file, (old_ts, old_ts))
        junction = temp_root / "junction"
        rj = subprocess.run(["cmd", "/c", "mklink", "/J", str(junction), str(outside)], capture_output=True, text=True, encoding="utf-8", errors="replace")
        if rj.returncode == 0:
            env = os.environ.copy()
            env["TEMP"] = str(temp_root)
            env["TMP"] = str(temp_root)
            r = run_ps(apply_ps1, ["-ActionIds", "WIN-01", "-BackupDir", str(td / "bk-temp"), "-SkipRestorePoint"], env=env)
            j1 = json.loads(r.stdout)
            item = j1["results"][0]
            assert_true(r.returncode == 0 and item["status"] == "applied", "WIN-01 applies with a fake TEMP root")
            assert_true(not old_file.exists(), "WIN-01 deletes an old file inside TEMP")
            assert_true(keep_file.exists(), "WIN-01 does not traverse a junction outside TEMP")
            drive = os.path.splitdrive(str(temp_root))[0] + "\\"
            assert_true(item["freed_on_volume"].upper() == drive.upper(), "WIN-01 reports the real volume")
            subprocess.run(["cmd", "/c", "rmdir", str(junction)], capture_output=True, text=True, encoding="utf-8", errors="replace")
        else:
            print("  [SKIP] junction guard test (mklink /J unavailable)")

        # Installer packaging: scripts/, references/ and the launcher must land in the skill dir.
        inst = td / "install"
        r = run_ps(str(ROOT / "install-skills.ps1"), ["-Target", "claude", "-InstallRoot", str(inst)])
        skill_dir = inst / ".claude" / "skills" / "win-boost"
        assert_true(r.returncode == 0 and (skill_dir / "run.ps1").exists(), "Installer copies run.ps1 into the skill")
        assert_true((skill_dir / "scripts" / "win-audit.ps1").exists(), "Installer copies scripts/ into the skill")
        assert_true((skill_dir / "references").exists(), "Installer copies references/ into the skill")
        r = run_ps(str(skill_dir / "run.ps1"), ["-Command", "list"])
        assert_true(r.returncode == 0 and len(json.loads(r.stdout)["actions"]) == 9, "Installed launcher resolves the packaged scripts")

    # Planner reads the real schema.
    audit = {
        "meta": {"tool": "zxyzx-device-boost/win-audit", "scenario": "balanced", "schema_version": "3.2"},
        "hardware_storage": {"data": {
            "logical_disks": [{"drive": "C:", "free_gb": 9.0, "free_pct": 7.5}],
            "commit": {"free_gb": 1.2, "free_pct": 5.0},
            "delivery_optimization": {"configured": True, "value": 1},
            "os_support": {"status": "eol", "note": "EOL"},
        }},
        "network": {"data": {"dns_latency_ms": {"median": 80.0}, "wifi": {"band": "2.4GHz"}}},
        "browsers": {"data": {"chrome": {"caches_mb": {"Default_Cache": 500.0}}}},
        "startup_tasks": {"data": {"registry_run_items": [], "startup_folders": [], "third_party_tasks": []}},
        "storage_pagefile": {"data": {"user_temp_reclaimable_mb": 300.0, "pagefile_reboot_required": True}},
    }
    with tempfile.TemporaryDirectory() as td_raw:
        ap = Path(td_raw) / "audit.json"
        ap.write_text(json.dumps(audit), encoding="utf-8")
        r = run_ps(plan_ps1, ["-Audit", str(ap), "-AsJson"])
        plan = json.loads(r.stdout)
        ids = [x["id"] for x in plan["recommended"]]
        assert_true(r.returncode == 0 and "WIN-01" in ids and "WIN-02" in ids and "WIN-04" in ids and "WIN-06" in ids, "win-plan recommends actions from the real schema")
        assert_true(any(x["code"] == "pagefile_reboot" for x in plan["manual"]), "win-plan surfaces the pagefile reboot requirement")

        r = run_ps(str(SCRIPTS / "compare-audit.ps1"), ["-Before", str(ap), "-After", str(ap)])
        assert_true(r.returncode == 0 and "HKCU/HKLM Run Items" in r.stdout and "DNS Resolve Median" in r.stdout, "PowerShell comparator renders schema 3.2 rows")


if __name__ == "__main__":
    test_static_safety()
    test_bash_syntax()
    test_docs_skill_sync()
    test_android_sh_edge_cases()
    test_mac_sh_non_darwin()
    test_ps1_pure_ascii()
    test_compare_audit()
    test_v3_android_apply_and_rollback()
    test_v3_render_report_html()
    test_v31_mac_apply_and_rollback()
    test_v31_tier4_and_skill_integrity()
    test_win_apply_powershell()
    print("\nALL STRESS, SYNC & EDGE-CASE TESTS PASSED (see [SKIP] lines for platform-limited checks).")
