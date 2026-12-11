# zxyzx-device-boost

面向 **Windows 10 / 11** 与 **Android（免 Root / ADB）** 的「先只读体检、后分级确认、先亮退路再动工、全程一键回滚」设备优化 Skill 与提示词仓库。

适配 **Google Antigravity（推荐搭配 Gemini 4 Neon）**、Codex、Claude Code 等支持本地命令行/ADB 执行的 AI 工具。

## 两种用法（任选其一）

### 方式一：一句话装成标准 Skill（推荐）
直接把本仓库地址发给 Antigravity / Codex / Claude Code，说一句：
```text
帮我安装这个仓库里的 Skill：https://github.com/zxyzx0430/zxyzx-device-boost
```
安装完成后，以后直接调用：
- `/win-boost`（优化 Windows 10 / 11 电脑，可附带 `场景：办公省电` 或 `场景：游戏低延迟`）
- `/android-boost`（通过免 Root ADB 优化安卓手机，可附带 `场景：日常续航` / `游戏流畅` / `老机救卡`）

### 方式二：打开即一键复制提示词（零安装）
| 平台 | 一键复制入口 | 对应 Skill 源码 |
| --- | --- | --- |
| **Windows 10 / 11** | [`windows/PROMPT.md`](./windows/PROMPT.md)（点代码块右上角复制） | [`skills/win-boost/SKILL.md`](./skills/win-boost/SKILL.md) |
| **Android（免 Root ADB）** | [`android/PROMPT.md`](./android/PROMPT.md)（点代码块右上角复制） | [`skills/android-boost/SKILL.md`](./skills/android-boost/SKILL.md) |

## 核心体验与安全护栏

- **首次零改动 + 懒人快捷选择**：Phase 1 先只读实测 6 大维度并输出 3 张标准表，结尾直接给 **回 `1`（仅执行零风险方案 S）/ 回 `2`（方案 S+A）/ 回具体编号** 三种快捷选项，绝不擅自改设置。
- **先亮一键还原救命命令，再动手修改**：Phase 2 动工前先把完整备份目录与一键还原脚本路径高亮打印出来；Windows 所有 `.ps1` 指令强制附带 `-ExecutionPolicy Bypass`，避免小白被系统执行策略红字拦截。
- **懂硬件与国产 ROM 防翻车**：Windows 自动区分笔记本/台式机及 AMD X3D / Intel 大小核；Android 遇到小米/OPPO/vivo 权限拦截时不报一屏红字，自动降级为给出精确的手机设置手动点击路径。
- **网络与 DNS 断网自动回滚**：改网卡参数或 Private DNS 前后自动测连通性与 Ping，一旦断连或延迟恶化立刻自动恢复原设置。
- **严守安全红线**：绝不关闭 Windows Defender/防火墙/系统更新，绝不 Root 或 `pm clear` 清数据，不碰登录态、Cookie、通话、短信、支付与温控保护。

## Android 端 3 步极简准备（免 Root）

1. **开启开发者选项**：手机打开「设置 → 关于手机」，连续点击「版本号 / OS 版本」7 次。
2. **打开 USB 调试**：进入「开发者选项」，打开 **USB 调试**（小米/HyperOS 建议顺便打开 **USB 调试（安全设置）**；OPPO/vivo 建议打开 **禁止权限监控**）。
3. **连接电脑确认**：用数据线连电脑，手机弹框点「始终允许」，在电脑终端运行 `adb devices` 看到 `device` 即可开始。（若电脑未装 ADB，可直接让 AI 帮你下载 Google 官方 `platform-tools`。）

## 最终输出效果示例（Phase 3 实测对比表样张）

> 以下为输出格式示例，实际运行将全部填充你本机实测数据（测不到的项直接标注受限，严禁猜测）。

| 维度 | 核心指标 | 优化前（实测） | 优化后（实测） | 变化幅度 | 备注（采样条件） |
| --- | --- | --- | --- | --- | --- |
| 内存 | 系统可用内存 / 浏览器内存占用 | 5.2 GB / 4.8 GB | 9.6 GB / 2.1 GB | 可用 +4.4 GB | 同 12 标签页复测 |
| 进程 | 常驻后台进程数 / 促销计划任务 | 184 / 9 项启用 | 142 / 0 项启用 | -42 进程 | 仅禁用，100% 可逆 |
| 存储 | C 盘剩余空间 | 28.4 GB (11.8%) | 51.7 GB (21.5%) | +23.3 GB | 仅清理缓存与临时文件 |
| 延迟 | 网关 Ping / 负载下外网 Ping | 4ms / 88ms | 2ms / 24ms | 峰值 -72% | 3 次采样中位数 |
| 显示 | 显示器当前实际刷新率 | 60 Hz | 144 Hz | 恢复高刷 | 立即生效 |

## 安全说明

- 本仓库仅包含纯文本 Skill 与提示词，不含任何编译好的二进制文件或来源不明的第三方优化器。
- Windows 版灵感源自 X 社区日文高赞优化工作流，已彻底移除日文输出指令与日本宽带术语（IPoE/W52），改写为国内通用中文版，并补齐了同精度 Android ADB 免 Root 版本与双端标准 Skill 结构。

## License

MIT
