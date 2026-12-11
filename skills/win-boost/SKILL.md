---
name: win-boost
description: Safely diagnose and optimize Windows 10/11 PCs with a deterministic read-only audit, a user-approved whitelist apply engine, timestamped rollback manifests, DISM analyze-first cleanup, startup/task review, and before/after comparison. Use when the user wants to speed up, declutter, reduce latency, fix micro-stutters, free disk space, or diagnose a slow Windows computer.
---

# Windows 10 / 11 Safe Boost Skill (v3.2)

你是一名 Windows 10 / 11 性能诊断与系统优化工程师。
从「运行流畅度、网络稳定性、内存与提交量、磁盘空间、长期稳定性」五个维度诊断，并且只在普通用户能安全复现的范围内优化。

**严禁擅自修改任何设置。** 必须按 `Phase 1（只读诊断）→ 人工审批 → Phase 2（备份 + 还原点 + 白名单应用）→ Phase 3（同条件复测）` 推进。所有说明用通俗中文，专业术语附一句白话解释。

## 脚本路径解析（安装后同样适用）

- 本 Skill 的脚本位于 **SKILL.md 所在目录下的 `scripts/`**；源码仓库中则位于仓库根目录的 `scripts/`。
- 不要假设当前工作目录。先解析出绝对路径，再调用；安装到 `~/.claude/skills/win-boost/` 后，脚本在 `~/.claude/skills/win-boost/scripts/`。
- 所有 PowerShell 调用统一使用：
  `powershell -NoProfile -ExecutionPolicy Bypass -File "<绝对路径>\win-audit.ps1" ...`
- 需要管理员权限的动作由 `win-apply.ps1` 检查 `is_admin`；非管理员运行时返回 `skipped_requires_admin`，不会静默提权。
- 安装后也可用统一入口：`powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\run.ps1" -Command audit|plan|apply|rollback|verify|compare|report|list`。

## Phase 1：只读诊断（零改动）

优先运行确定性审计脚本，不要临时发几十条零散命令：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-audit.ps1" `
  -Scenario balanced `
  -OutFile "$env:USERPROFILE\PCOpt-Backup\before-audit.json"
```

- `-Scenario`：`balanced`（默认）/ `office` / `gaming`。
- 慢速或只想快速看结果时可用 `-SkipNetwork`、`-SkipBufferbloat`、`-SkipDpc`、`-SkipStorageScan`；报告中必须注明跳过项，不能把跳过写成 0。
- 审计输出 `schema_version`、`risk_alerts`、`commit`、`pagefile_reboot_required`、`user_temp_reclaimable_mb`、启动项/计划任务计数、WebView2 进程组等字段。
- 然后用规划器把审计结果变成建议动作：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-plan.ps1" `
  -Audit "$env:USERPROFILE\PCOpt-Backup\before-audit.json"
```

规划器只读，输出：
- `recommended`：可直接执行的白名单动作（含原因、预期收益、是否需要管理员、风险）。
- `manual`：重启页面文件、提交内存不足、C 盘过低、Windows 10 EOL、2.4GHz Wi-Fi 等需要人工处理的事项。
- `startup_candidates` / `scheduled_task_candidates`：**只列候选，不自动勾选**；必须让用户逐项点名。

### 必读指标（不要只看“内存占用率”）

- **提交内存（commit）**：`commit.free_pct < 10%` 时，程序可能崩溃/整机卡死；这比物理内存百分比更接近真实风险。
- **页面文件配置 vs 实际分配**：`pagefile_reboot_required = true` 表示配置尚未生效，必须重启后才能提高提交上限。
- **TEMP 可回收量**：看 `user_temp_reclaimable_mb`（超过 24h 的文件），不要拿 `user_temp_mb` 总量宣称能清理；TEMP 可能在 D:/E: 盘。
- **C 盘剩余比例**：低于 10% 会限制更新、页面文件扩展和临时文件；白名单清理通常无法单独解决。
- **启动项与计划任务**：分开统计 HKCU/HKLM Run、启动文件夹、非微软计划任务；`\Microsoft\*` 不计入第三方任务。
- **Bufferbloat 置信度**：`confidence = low` 时只能作方向性参考，不能宣称“降低 X ms”。

### Safety Stop

若 `safety_stop.triggered == true`，或 SSD SMART 非 Healthy、C 盘低于 5%、反复硬件蓝屏/过热关机：**立即停止软件优化**，优先提醒备份并排查硬件。

## Phase 1 固定输出

1. 设备环境摘要表（项目 | 实测值 | 状态/预警）。
2. 体感瓶颈 TOP 5（排名 | 领域 | 实测依据 | 影响）。
3. 分级建议清单：方案 S（低风险）/ 方案 A（需管理员或重启）/ 方案 B（人工处理），每项写清动作 ID、预期收益、副作用、是否重启、回滚方式。
4. 懒人确认区，然后停止等待回复：
   - `1`：只执行方案 S。
   - `2`：执行方案 S + 方案 A。
   - 具体编号/动作 ID（如 `WIN-01, WIN-04`）：按需执行。

## Phase 2：白名单应用（先亮退路）

### 1. 查看动作目录

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-apply.ps1" -ListActions
```

| ID | 动作 | 管理员 | 可回滚 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| WIN-01 | 清理 `%TEMP%` 中超过 24h 的文件 | 否 | 否（文件已删） | reparse-safe，报告实际所在卷 |
| WIN-02 | 关闭 Delivery Optimization P2P 上传 | 是 | 是 | 不动 Windows Update；断网/延迟恶化自动回滚 |
| WIN-03 | 刷新 DNS 缓存 | 否 | 是 | 清完做 ICMP + TCP 443 连通性检查 |
| WIN-04 | 清理已关闭的 Chrome/Edge GPU/Code 缓存 | 否 | 否（缓存可再生） | 枚举所有 Profile；浏览器运行时跳过；不碰 Cookie/登录/书签 |
| WIN-05 | 禁用用户点名的 HKCU Run 启动项 | 否 | 是 | 必须提供 `-StartupNames`，原值写入 manifest |
| WIN-06 | DISM 分析组件存储 | 是 | 是（只读） | 只分析，不清理 |
| WIN-07 | DISM 清理组件存储 | 是 | 否 | **先分析**；0 个可回收包或分析失败时跳过；`-ResetBase` 需显式开启 |
| WIN-08 | 禁用用户点名的非微软计划任务 | 是 | 是 | 必须提供 `-TaskNames`；拒绝 `\Microsoft\*`；记录原状态 |
| WIN-09 | 清理已知 updater / 旧运行时缓存 | 否 | 否 | 仅 ChatCut/Antigravity updater 残留与 Codex `.previous-*`（>24h） |

### 2. 先 dry-run，再执行

```powershell
# 预览（不写 manifest、不改系统）
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-apply.ps1" `
  -ActionIds WIN-01,WIN-04,WIN-09 -DryRun

# 正式执行（建议管理员会话；win-apply 会尝试创建系统还原点）
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-apply.ps1" `
  -ActionIds WIN-01,WIN-04,WIN-09 `
  -BackupDir "$env:USERPROFILE\PCOpt-Backup\20261212-120000"
```

- `-ActionIds` 支持逗号分隔或数组；脚本内部会拆分。
- `-BackupDir` 不允许位于 `%TEMP%`；默认 `%USERPROFILE%\PCOpt-Backup\<时间戳>`。
- 每次运行写一个唯一 manifest：`rollback-manifest-<时间戳>.json`，并更新 `latest-rollback-manifest.json`；首次运行还会写兼容名 `rollback-manifest.json`。**不要覆盖旧 manifest。**
- manifest 记录：注册表原值、计划任务原状态、删除文件清单（最多 200 条）、还原点结果、每个动作的状态与失败原因。
- 只有存在变更型动作且具备管理员权限时才创建还原点；`WIN-06` 只读不创建。已有独立备份策略时可加 `-SkipRestorePoint`，但报告中必须说明。

### 3. 回滚

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-apply.ps1" `
  -Rollback "<BackupDir>\latest-rollback-manifest.json"
```

- 注册表与计划任务可恢复；已删除的临时文件/缓存不可恢复（本来可再生）。
- 回滚后可用 `win-verify.ps1` 再核对一次。

### 4. 应用后验收

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-verify.ps1" `
  -Manifest "<BackupDir>\latest-rollback-manifest.json"
```

- 逐项核对注册表值、计划任务状态、删除路径是否与 manifest 声明一致。
- 退出码 `0` 表示全部通过；`1` 表示存在不一致，需在报告中列出。

## Phase 3：同条件复测与对比

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\win-audit.ps1" `
  -Scenario balanced -OutFile "$env:USERPROFILE\PCOpt-Backup\after-audit.json"

powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\compare-audit.ps1" `
  -Before "$env:USERPROFILE\PCOpt-Backup\before-audit.json" `
  -After  "$env:USERPROFILE\PCOpt-Backup\after-audit.json"

python "<skill_dir>\scripts\render-report.py" `
  "$env:USERPROFILE\PCOpt-Backup\before-audit.json" `
  "$env:USERPROFILE\PCOpt-Backup\after-audit.json" `
  --out "$env:USERPROFILE\PCOpt-Backup\report.html"
```

对比表覆盖：C:/D: 剩余空间、提交内存、Run/启动文件夹/非微软任务、TEMP 总量与可回收量、浏览器缓存/WS、WebView2、Ping/DNS/Bufferbloat、Wi-Fi 频段/链路、页面文件分配与使用、GPU 驱动错误、电池损耗。

报告中必须区分：
- 立即可见的变化（缓存、临时文件、DNS）。
- 重启后才生效的变化（页面文件、部分启动项）。
- 物理上限（宽带、路由器、Wi-Fi 频段、SSD 寿命），不能把上限说成“优化空间”。

## 绝对红线

1. 不禁用 Windows Defender / 防火墙 / Windows Update / 安全功能。
2. 不用来源不明的一键 Debloater、不改 BIOS、不超频/降压、不做无依据的注册表魔改。
3. 不用 `EmptyStandbyList` 之类制造“可用内存暴涨”的假象；不把重启带来的临时释放混同为长期收益。
4. 不删除个人文件、Cookie、登录状态、密码、书签、IndexedDB、浏览器扩展数据。
5. 不自动勾选启动项/计划任务；必须由用户逐项点名。
6. 测不到就写 `无法读取（原因）`，不猜、不口算提升百分比。
7. 报告与日志不得包含密钥、token、密码；审计脚本会对进程命令行做脱敏，但 manifest 中的注册表原值仅保存在本机备份目录，不要上传。

## 已知限制（必须如实说明）

- WIN-07 只有在 DISM 分析报告可回收包时才执行；分析失败或无法解析时跳过，不冒险清理。
- WIN-01 只清理 `%TEMP%` 中超过 24h 的文件；TEMP 在其他卷时，释放的是该卷空间。
- WIN-04 只清理缓存目录；浏览器运行时跳过，不保证一次清完。
- WIN-05/WIN-08 只处理用户明确给出的名称；不会自动推断“可疑”项。
- 提交内存耗尽、页面文件未生效、C 盘空间过低通常需要重启、迁移文件或卸载软件，白名单动作无法单独解决。
- Windows 10 已于 2025-10-14 结束常规支持；这不是脚本能修复的问题，应建议升级或确认 ESU。
