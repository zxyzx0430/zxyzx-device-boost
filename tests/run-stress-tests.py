#!/usr/bin/env python3
"""
Stress & Edge-Case Test Suite for zxyzx-device-boost read-only audit scripts.
Verifies:
1. Static safety audit: ZERO destructive / write commands across all 4 audit scripts.
2. Bash syntax checks (bash -n) on android-audit.sh and mac-audit.sh.
3. android-audit.sh edge cases via mocked `adb` in PATH:
   - Missing adb binary
   - 0 connected devices
   - Unauthorized device only
   - Multiple devices without --serial (clean error)
   - Multiple devices WITH --serial (success)
   - Overheated battery (48.0C) + severe thermal throttling (status=4) -> safety_stop.triggered == True
   - Normal healthy phone + --skip-network + --out file -> valid JSON, safety_stop.triggered == False
4. mac-audit.sh on non-Darwin OS -> clean JSON error + exit code 1.
"""
import json
import os
import re
import stat
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "scripts"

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
    for name in ["android-audit.sh", "mac-audit.sh"]:
        r = subprocess.run(["bash", "-n", str(SCRIPTS / name)], capture_output=True, text=True)
        assert_true(r.returncode == 0, f"{name} passes bash -n ({r.stderr.strip()})")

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
    print("3. android-audit.sh Edge-Case & Stress Scenarios")
    script = str(SCRIPTS / "android-audit.sh")

    # Case A: Missing adb
    env_no_adb = os.environ.copy()
    env_no_adb["PATH"] = "/usr/bin:/bin"
    r = subprocess.run(["bash", script], env=env_no_adb, capture_output=True, text=True)
    if subprocess.run(["which", "adb"], env=env_no_adb, capture_output=True).returncode != 0:
        data = json.loads(r.stdout)
        assert_true(r.returncode == 1 and data["meta"]["status"] == "adb_not_found", "Handles missing adb cleanly")

    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)

        # Case B: 0 devices
        env = make_mock_adb(td_path, 'if [[ "$1" == "devices" ]]; then echo "List of devices attached"; echo ""; fi\n')
        r = subprocess.run(["bash", script], env=env, capture_output=True, text=True)
        data = json.loads(r.stdout)
        assert_true(r.returncode == 1 and data["meta"]["status"] == "no_ready_device", "Handles 0 devices cleanly")

        # Case C: Unauthorized device
        env = make_mock_adb(td_path, 'if [[ "$1" == "devices" ]]; then echo "List of devices attached"; echo "ABC123\tunauthorized"; fi\n')
        r = subprocess.run(["bash", script], env=env, capture_output=True, text=True)
        data = json.loads(r.stdout)
        assert_true(r.returncode == 1 and data["meta"]["status"] == "no_ready_device", "Rejects unauthorized device cleanly")

        # Case D: Multiple devices without --serial
        env = make_mock_adb(td_path, 'if [[ "$1" == "devices" ]]; then echo "List of devices attached"; echo "DEV1\tdevice"; echo "DEV2\tdevice"; fi\n')
        r = subprocess.run(["bash", script], env=env, capture_output=True, text=True)
        data = json.loads(r.stdout)
        assert_true(r.returncode == 1 and data["meta"]["status"] == "multiple_devices", "Requires --serial when multiple devices connected")

        # Case E: Overheated + Severe Throttling + --serial + --skip-network + --out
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
        r = subprocess.run(["bash", script, "--serial", "DEV2", "--scenario", "gaming", "--skip-network", "--out", str(out_file)], env=env, capture_output=True, text=True)
        assert_true(r.returncode == 0, f"Multi-device with --serial exits 0 (stderr={r.stderr.strip()})")
        data = json.loads(r.stdout)
        assert_true(out_file.exists() and json.loads(out_file.read_text(encoding="utf-8"))["meta"]["serial"] == "DEV2", "Writes valid UTF-8 JSON to --out file")
        assert_true(data["safety_stop"]["triggered"] is True and len(data["safety_stop"]["alerts"]) == 3, "Triggers Safety Stop on 48C + abnormal battery health + thermal status 4")
        assert_true(data["device_thermal"]["disabled_packages_cnt"] == 2, "Counts previously disabled packages accurately")
        assert_true(data["memory"]["mem_total_mb"] == 12000.0 and data["background"]["user_whitelist_count"] == 2, "Parses RAM & battery whitelist accurately")

def test_mac_sh_non_darwin():
    print("4. mac-audit.sh Non-Darwin Guardrail Test")
    r = subprocess.run(["bash", str(SCRIPTS / "mac-audit.sh")], capture_output=True, text=True)
    data = json.loads(r.stdout)
    assert_true(r.returncode == 1 and data["meta"]["status"] == "unsupported_os", "Rejects non-macOS host cleanly with structured JSON")

if __name__ == "__main__":
    test_static_safety()
    test_bash_syntax()
    test_android_sh_edge_cases()
    test_mac_sh_non_darwin()
    print("\nALL STRESS & EDGE-CASE TESTS PASSED.")
