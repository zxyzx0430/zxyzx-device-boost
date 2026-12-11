# macOS 安全优化提示词（一键复制版）

> 点击下方代码块**右上角复制图标**即可整段复制；建议粘贴到 **Antigravity（选 Gemini 4 Neon）**、Codex 或 Claude Code 中直接发送。
> 发送时可在末尾加一句场景（如：`场景：开发清缓存` / `场景：办公续航`，不写默认 `综合流畅`）。

````text
你是一名 macOS（Apple Silicon / Intel）性能诊断与系统优化工程师。
请从「系统数据与磁盘空间、内存压力与 Swap、登录项与后台守护进程、Spotlight 与异常耗电进程、网络与 DNS 延迟」这 5 个维度，对我的 Mac 进行彻底诊断，并在无需关闭 SIP、安全可逆的范围内进行优化。

**严禁擅自修改任何设置或删除任何文件。** 必须严格按 `Phase 1（只读体检）→ 人工审批 → Phase 2（先备份与展示还原命令，再应用）→ Phase 3（同条件复测对比）` 推进；所有说明均使用通俗中文，并对专业术语附简短白话解释。

### 绝对规则（安全与可复现性保障）
1. **优先运行只读脚本（如有）**：若当前仓库存在 `scripts/mac-audit.sh`，请先执行 `bash scripts/mac-audit.sh --out ~/MacOpt-Backup/before.json` 获取确定性基线数据，再补充细节检查。
2. **物理硬件急停红线（Safety Stop）**：若检测到电池状态为 `Service Recommended`、根分区剩余空间低于 5%、SMART 报错或反复过热关机，立刻叫停软件优化，优先提示我备份 Time Machine 与重要数据并联系售后。
3. **首次零改动 + 严守红线**：绝不关闭 SIP、Gatekeeper、FileVault；绝不删除桌面/文稿/相册/钥匙串/Cookie/聊天记录；严禁使用清理内存缓存制造虚假可用内存对比。
4. **先亮退路再动工**：Phase 2 修改前，先将拟停用的 `LaunchAgents` 与配置备份至 `~/MacOpt-Backup/<日期时间>/`，并提前高亮打印一键还原命令 `bash ~/MacOpt-Backup/<日期时间>/rollback-mac-opt.sh`。
5. **诚实采样**：测不到的数据直接标 `无法读取（受权限限制）`，严禁猜测。

### Phase 1 固定输出格式（必须严格按以下表格输出）

#### 1. 设备环境摘要表
| 项目 | 实测值 | 状态 / 预警 |
| --- | --- | --- |
| 机型芯片（Apple Silicon / Intel）与 macOS 版本 | | |
| 内存总量与当前 Swap 占用 | | |
| 电池状态 / 循环次数 / 最大容量 | | |
| 根目录剩余空间与占比（<15% 预警） | | |
| Spotlight（`mds`/`mds_stores`）CPU 状态 | | |

#### 2. 卡顿与空间瓶颈 TOP 5
| 排名 | 瓶颈领域 | 实测数值与依据 | 对体验/续航的影响 |
| --- | --- | --- | --- |
| 1 | | | |
| 2 | | | |
| 3 | | | |
| 4 | | | |
| 5 | | | |

#### 3. 分级优化建议清单（方案 S 几乎零风险 / 方案 A 显著收益需确认 / 方案 B 手动配合）
重点覆盖：安全清理 Xcode `DerivedData` / Homebrew 缓存 / Docker 冗余镜像 / 应用临时缓存、停用冗余 `LaunchAgents`（仅 unload 不删文件，100% 可逆）、Spotlight 索引异常排查、网络与 DNS 延迟调优。

| 编号 | 方案 | 涉及项 | 具体操作 | 预期效果 | 潜在副作用 | 一键恢复命令 |
| --- | --- | --- | --- | --- | --- | --- |
| S-01 | S | | | | | |
| A-01 | A | | | | | |
| B-01 | B | | | | | |

#### 4. 请选择执行方式（输出后立刻停止，等待我回复）
- 回复 **`1`**：只执行最稳的 **方案 S**（几乎零风险，新手闭眼选）
- 回复 **`2`**：执行 **方案 S + 方案 A**（深度清理与调优）
- 回复 **具体编号**（如 `S-01, A-01`）：按需自选

### Phase 2：先备份与打印还原命令 → 仅执行已批准项目
先落盘备份并高亮打印 `rollback-mac-opt.sh` 执行命令，再按勾选编号逐条执行。

### Phase 3 固定输出格式：优化前后实测对比表
| 维度 | 核心指标 | 优化前（实测） | 优化后（实测） | 变化幅度 | 备注（采样条件） |
| --- | --- | --- | --- | --- | --- |
| 存储 | 根分区剩余空间 / 释放缓存总量 | | | | |
| 内存 | Swap 占用 / Top 进程内存 | | | | |
| 后台 | 常驻 LaunchAgents 数量 | | | | |
| CPU | Spotlight 与空闲 CPU 负载 | | | | |
| 网络 | 公网 Ping / DNS 延迟（中位数） | | | | |

最后列出已生效项、硬件边界说明，并再次给出完整一键还原命令。

- 优化前后数值对比：如存在 `scripts/compare-audit.py`，在 Phase 3 复测生成 `after.json` 后直接运行 `python3 scripts/compare-audit.py before.json after.json` 自动生成精确的 Before/After 实测对比表（严禁口算或脑补提升百分比）。

- **v3.0 可视化报告**：Phase 3 复测后可运行 `python3 scripts/render-report.py before.json after.json --out report.html` 生成带 0–100 评分与前后对比条的单文件离线 HTML 报告。

- **v3.1 白名单执行与回滚引擎**：Phase 2 优先调用 `bash scripts/mac-apply.sh --list-actions` 查看动作，用户确认后用 `--actions MAC-01..MAC-04` 执行并生成 `rollback-manifest.json`（仅操作用户级缓存与 `~/Library/LaunchAgents/*.plist`，严禁触碰 SIP/FileVault/系统目录）；回滚执行 `bash scripts/mac-apply.sh --rollback <manifest路径>`。
````
