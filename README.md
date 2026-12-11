# zxyzx-device-boost (v3.2)

面向 **Windows 10 / 11**、**Android（免 Root / ADB）** 与 **macOS（Apple Silicon / Intel）** 的全平台「确定性只读体检脚本 + 分级确认 + 双重回滚」设备优化 Skill 与提示词仓库。

适配 **Google Antigravity（推荐搭配 Gemini 4 Neon）**、Codex、Claude Code 等支持本地命令行/ADB 执行的 AI 工具。

## 为什么是“工程级 Skill”，而不是普通优化提示词？

| 对比项 | 网上常见的纯文本优化提示词 | `zxyzx-device-boost` v3.2 |
| --- | --- | --- |
| **体检方式** | AI 现场瞎拼 20～30 条命令，慢、烧 Token、易报错 | 内置 **4 个确定性只读体检脚本**（`scripts/*-audit.*`），10 秒一次采完 6 维 JSON，零命令幻觉 |
| **硬件安全急停** | 只管硬跑，不管硬件坏没坏 | 内置 **Safety Stop**：SSD SMART 异常、手机 >=45°C/鼓包、C 盘 <5% 立刻叫停优先保数据 |
| **退路与权限防坑** | 还原命令藏在最后；PowerShell 拦截满屏红字 | 动工前先亮一键还原命令 + Windows 系统还原点；全命令自带 `-ExecutionPolicy Bypass`；国产 ROM 权限受限温和降级为手动路径 |
| **真实度与防玄学** | 容易用清待机内存/重启假装提速 | 写死 **反安慰剂铁律** + 多次采样中位数 + 固定前后对比表，测不到直接标受限 |

## 两种用法（任选其一）

### 方式一：一句话装成标准 Skill（推荐）
把本仓库地址发给 Antigravity / Codex / Claude Code，说一句：
``text
帮我安装这个仓库里的 Skill：https://github.com/zxyzx0430/zxyzx-device-boost
``
安装完成后直接调用：
- `/win-boost`（Windows 10 / 11，可选 `场景：办公省电` / `游戏低延迟` / `综合流畅`）
- `/android-boost`（Android 免 Root ADB，支持 USB 与无线调试，可选 `日常续航` / `游戏流畅` / `老机救卡`）
- `/mac-boost`（macOS Apple Silicon / Intel，清理系统数据、Xcode/Homebrew/Docker 缓存与后台）

### 方式二：打开即一键复制提示词（零安装）
| 平台 | 一键复制入口 | 标准 Skill 源码 | 确定性只读体检脚本 |
| --- | --- | --- | --- |
| **Windows 10 / 11** | [`windows/PROMPT.md`](./windows/PROMPT.md) | [`skills/win-boost/SKILL.md`](./skills/win-boost/SKILL.md) | [`scripts/win-audit.ps1`](./scripts/win-audit.ps1) / [`scripts/win-plan.ps1`](./scripts/win-plan.ps1) |
| **Android（免 Root）** | [`android/PROMPT.md`](./android/PROMPT.md) | [`skills/android-boost/SKILL.md`](./skills/android-boost/SKILL.md) | [`scripts/android-audit.ps1`](./scripts/android-audit.ps1) / [`android-audit.sh`](./scripts/android-audit.sh) |
| **macOS** | [`mac/PROMPT.md`](./mac/PROMPT.md) | [`skills/mac-boost/SKILL.md`](./skills/mac-boost/SKILL.md) | [`scripts/mac-audit.sh`](./scripts/mac-audit.sh) / [`scripts/compare-audit.py`](./scripts/compare-audit.py) |

## Android 端 3 步极简准备（支持 USB 线或 Android 11+ 免线无线调试）

1. **开启开发者选项**：手机打开「设置 → 关于手机」，连续点击「版本号 / OS 版本」7 次。
2. **打开调试开关**：
   - **有数据线**：进入「开发者选项」→ 打开 **USB 调试**（小米/HyperOS 顺便开 **USB 调试（安全设置）**；OPPO/vivo 开 **禁止权限监控**）。
   - **无数据线（Android 11+ 同 Wi-Fi）**：打开 **无线调试** → 点「使用配对码配对设备」，在电脑运行 `adb pair <IP:端口>` 再 `adb connect <IP:端口>`。
3. **验证与安全收尾**：终端运行 `adb devices` 显示 `device` 即可开始；优化验收完成后，**建议关闭 USB 调试 / 无线调试**，防止公共充电口风险。

## 最终输出效果示例（Phase 3 实测对比表样张）

> 以下为输出格式示例，实际运行将全部填充你本机实测数据（测不到的项直接标注受限，严禁猜测）。

| 维度 | 核心指标 | 优化前（实测） | 优化后（实测） | 变化幅度 | 备注（采样条件） |
| --- | --- | --- | --- | --- | --- |
| 内存 | 系统可用内存 / 浏览器内存占用 | 5.2 GB / 4.8 GB | 9.6 GB / 2.1 GB | 可用 +4.4 GB | 同 12 标签页复测 |
| 进程 | 常驻后台进程数 / 促销计划任务 | 184 / 9 项启用 | 142 / 0 项启用 | -42 进程 | 仅禁用，100% 可逆 |
| 存储 | C 盘剩余空间 | 28.4 GB (11.8%) | 51.7 GB (21.5%) | +23.3 GB | 仅清理缓存与临时文件 |
| 延迟 | 网关 Ping / 负载下外网 Ping | 4ms / 88ms | 2ms / 24ms | 峰值 -72% | 3 次采样中位数 |
| 显示 | 显示器当前实际刷新率 | 60 Hz | 144 Hz | 恢复高刷 | 立即生效 |

## 自动化压力与安全测试

仓库内置 [`tests/run-stress-tests.py`](./tests/run-stress-tests.py)，对所有只读脚本执行静态只读红线审计（验证零破坏性写入命令）、语法检查与多场景异常 Mock 压测（无 ADB、0 设备、未授权、多设备、48°C 过热急停、非 macOS 拦截）。

## License

MIT


## v3.2 正确性、回滚与产品化升级
- **审计准确性**：新增提交内存（commit）、页面文件配置 vs 实际分配、TEMP 24h+ 可回收量、Windows 10 EOL、电池损耗、DPC/ISR、当前 CPU Top、WebView2 进程组；启动项与计划任务分开统计，`\Microsoft\*` 不再计入第三方任务。
- **白名单扩容**：动作从 5 个扩展到 9 个（WIN-01…WIN-09），新增 DISM 分析/分析后清理、用户点名计划任务、已知 updater/旧运行时缓存；`-ListActions` 标注管理员、可回滚、重启与预期收益。
- **回滚安全**：每次运行写唯一 manifest + `latest-rollback-manifest.json`，不再覆盖旧记录；网络看门狗支持 ICMP + TCP 443 与延迟阈值；DISM 分析失败或 0 可回收包时绝不清理。
- **新工具**：`win-plan.ps1` 从审计 JSON 生成建议动作与人工项；`win-verify.ps1` 按 manifest 核对注册表、计划任务与删除路径。
- **对比与报告**：两个对比器与 HTML 报告改用实际 schema，覆盖磁盘/提交内存/启动项/TEMP 可回收量/WebView2/页面文件；修复 DNS 与启动项长期显示 `N/A`/`0` 的问题。
- **安装包**：`install-skills.ps1/.sh` 现在把 `scripts/` 与 `references/` 一并装入每个 skill，安装前备份旧目录，`all` 包含 Cursor，并做安装后自检。
- **隐私**：审计写入 JSON 前会脱敏进程命令行中的 token/key/password/Bearer 等敏感参数。

## v3.0 Agent-First 升级亮点
- **零幻觉白名单执行与回滚引擎**：新增 `scripts/win-apply.ps1` 与 `scripts/android-apply.sh`（支持 `--list-actions` / `--dry-run` / `--rollback`），内置核心系统/支付包防误伤黑名单与断网自动回滚。
- **硬核探针补全**：`scripts/win-audit.ps1` 新增真实 **Bufferbloat 负载延迟压测**、**VPN/代理虚拟网卡自动检测**、**Chrome/Edge 进程分类与重复广告拦截扩展扫描**。
- **零 Python 依赖对比 + 离线 HTML 报告**：新增原生 PowerShell 对比器 `scripts/compare-audit.ps1` 与单文件离线可视化报告生成器 `scripts/render-report.py`（0–100 评分 + Before/After 对比卡）。


## 一键安装全部 Skills（Claude Code / Codex / Gemini / Cursor）
- **Windows (PowerShell)**：`powershell -NoProfile -ExecutionPolicy Bypass -File .\install-skills.ps1`
- **macOS / Linux**：`bash ./install-skills.sh`
- 安装器会把 `SKILL.md`、`scripts/`、`references/` 一起复制到目标 skill 目录；已存在的同名 skill 会先移动到 `_backup/<skill>-<时间戳>`，不会直接删除。
- `-Target all` 覆盖 Claude Code、Codex/Agents、Gemini 与 Cursor；测试时可用 `-InstallRoot <临时目录>` 避免污染真实用户目录。
- **v3.1 三端完全对称**：补齐 `scripts/mac-apply.sh`、`scripts/android-apply.ps1` 与共享 4 级核心包防误伤规则库 `references/android-protected-tiers.json`。
