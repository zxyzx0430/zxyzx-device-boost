# zxyzx-device-boost

面向 **Windows 10 / 11** 与 **Android（免 Root / ADB）** 的「先只读体检、后分级确认、全程可一键回滚」设备性能优化提示词仓库。

适配 **Google Antigravity（推荐搭配 Gemini 4 Neon）**、Codex、Claude Code 等支持本地命令行/ADB 执行的 AI 工具。

## 包含内容

| 平台 | 提示词文件 | 核心能力 | 安全护栏 |
| --- | --- | --- | --- |
| **Windows 10 / 11** | [`windows/PROMPT.md`](./windows/PROMPT.md) | 硬件与高刷屏、网络与 Bufferbloat/百兆网线排查、Chrome/Edge 内存拆解、USB/鼠标微卡顿、开机启动与计划任务、虚拟内存与 NTFS | 首次零改动、备份与三件套脚本、识别笔记本与 X3D/大小核、改网卡断网自动回滚、绝不动 Defender/个人数据 |
| **Android（免 Root）** | [`android/PROMPT.md`](./android/PROMPT.md) | RAM/ZRAM/Swap 压力、CPU/温度/温控降频、常驻后台与电池白名单交叉筛选、高刷/动画/ART 编译状态、应用缓存与存储大户、Wi-Fi 与 DNS 延迟 | 严禁 Root 与 `pm clear` 清数据、保护通话/支付/短信/主通知、快照备份与一键还原脚本、改 DNS 断网自动回滚、测不到严禁猜测 |

## 统一工作流（双端对齐精度）

两份提示词均强制按 **3 阶段闭环 + 固定表格输出** 执行：

1. **Phase 1（严格只读体检）**：实测 6 大维度并输出固定格式的「设备环境摘要表」「瓶颈 TOP 5 表」「方案 S / A / B 三级优化清单表」，**自动停止等待人工勾选**。
2. **Phase 2（先备份，再按勾选执行）**：先生成完整状态快照和「应用 / 验证 / 一键还原」三件套脚本，仅执行你批准的编号；网络与 DNS 改动内置断网自动回滚。
3. **Phase 3（同条件复测对比）**：输出固定格式的「优化前后实测对比表」，明确区分立即生效项、重启生效项与硬件/线路物理上限，并附一行命令一键还原步骤。

## 快速上手

### Windows 端
1. 打开 [`windows/PROMPT.md`](./windows/PROMPT.md) 全文复制。
2. 粘贴到 Antigravity（选 Gemini 4 Neon）、Codex 或 Claude Code 中发送。
3. 查看 Phase 1 报告后，回复你想执行的方案或编号（新手建议先只选 **方案 S**）。

### Android 端（免 Root）
1. 手机开启「开发者选项 → USB 调试」，用数据线连接电脑并确认 `adb devices` 显示 `device`。
2. 打开 [`android/PROMPT.md`](./android/PROMPT.md) 全文复制，粘贴到支持本地命令行的 AI 工具中发送。
3. 查看 Phase 1 报告后逐条确认执行项，完成后核对前后对比表；如需恢复，直接运行生成的一键还原脚本。

## 安全说明

- 本仓库仅提供纯文本提示词，不包含任何二进制可执行文件或第三方优化器。
- 所有改动脚本均由 AI 在本地现场生成、明文展示并做语法检查，执行前请务必核对清单。
- Windows 版灵感源自 X 社区日文高赞优化工作流，已去除日文输出指令及日本宽带专有术语（IPoE/W52），改写为国内通用中文版，并补齐了同精度 Android ADB 免 Root 版本与统一表格对比模板。

## License

MIT
