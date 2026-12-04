# AntigravityHUD

轻量级 macOS 原生悬浮额度监控挂件（`LSUIElement = true`，无 Dock 图标与菜单栏常驻图标），自动读取本地运行的 Antigravity Language Server 额度数据，以半透明毛玻璃胶囊的形式吸附在 Antigravity 窗口顶部标题栏，并随窗口移动、最小化或遮挡自动同步显隐。

## 效果预览

![悬浮胶囊](https://i.imgur.com/t1T8aS7.png)

![主界面概览与额度详情](https://i.imgur.com/twRNxpD.png)

![配速分析与单模型明细](https://i.imgur.com/OyfccPx.png)

![悬浮窗位置微调与设置](https://i.imgur.com/SQQwOfM.png)

## 核心特性

- **实时本地额度抓取**：自动探测本地 Antigravity 守护进程（`~/.gemini/antigravity/daemon/*.json` 及 `ps`/`lsof` 兜底），每 30 秒拉取周额度（Weekly Limit）、5 小时窗口（5h Limit）、订阅等级及单模型明细；获取失败时直接提示「获取不到」，不使用虚假 Mock 数据。
- **智能配速与“省着用”评估**：
  - 按工作日作息（周一至周五 `09:30 - 20:00` 权重 `1.0`，周末按每天 `1` 有效小时折算）计算有效剩余工时 $T_{\text{work}}$ 与安全可用配速 $R_{\text{avail}}$。
  - 在 `UserDefaults` 中平滑持久化历史基准消耗速率 $R_{\text{base}}$，结合剩余额度推算「按此节奏可用 X.X 天」。
  - 输出三档状态：**余裕** / **注意** / **省着用**。
- **窗口追踪与无焦点悬浮**：
  - 基于 `NSWorkspace` 与 `AXObserver`（Accessibility API）追踪 Antigravity 窗口及标题含 `agy` / `antigravity` 的终端窗口。
  - 使用 `NSPanel`（`.nonactivatingPanel` + `.floating`），点击不抢占 IDE 键盘焦点。
- **主程序详情与位置微调**：
  - 点击悬浮胶囊即可打开主窗口，查看权限授权状态、各模型分组（Gemini / Claude & GPT 等）详细额度、单模型 5h 明细与配速分析。
  - 支持在主界面通过 **上 / 下 / 左 / 右** 方向键实时微调悬浮胶囊偏移并「保存固定」（持久化至 `UserDefaults`）。

## 环境要求

- macOS 13.0+
- Swift 5.9+（Command Line Tools 或 Xcode）
- 本地已安装并运行 Antigravity

## 快速构建与运行

```bash
cd AntigravityHUD
chmod +x scripts/build_app.sh
./scripts/build_app.sh
```

脚本会自动执行 `swift build -c release`，组装 `AntigravityHUD.app`，并优先使用本机钥匙串中的 `Apple Development` 证书签名（若无则回退至 ad-hoc 签名 `-`）。

安装到应用程序目录并启动：

```bash
mkdir -p /Applications/AntigravityHUD
ditto AntigravityHUD.app /Applications/AntigravityHUD/AntigravityHUD.app
open /Applications/AntigravityHUD/AntigravityHUD.app
```

> **提示（辅助功能权限）**：首次运行后点击主界面的「打开系统设置授权」，在「系统设置 → 隐私与安全 → 辅助功能」中勾选 `AntigravityHUD`。使用稳定的 `Apple Development` 证书签名后，后续重新编译覆盖无需重复授权。

## 目录结构

```text
AntigravityHUD/
├── Package.swift                  # SPM 配置 (macOS 13.0+)
├── Info.plist                     # 权限描述与 LSUIElement=true
├── Sources/
│   ├── main.swift                 # App 入口与主窗口生命周期管理
│   ├── Models/
│   │   └── QuotaModels.swift      # 额度快照、分组及配速评估模型
│   ├── Services/
│   │   ├── QuotaFetcher.swift     # 本地进程探测与额度接口读取
│   │   ├── PaceAnalyzer.swift     # 作息加权配速与可用天数预测
│   │   └── WindowTracker.swift    # Accessibility API 窗口追踪与偏移锚定
│   └── UI/
│       ├── FloatingHUDPanel.swift # 无焦点抢占的 NSPanel 悬浮容器
│       ├── HUDContentView.swift   # 精简双进度条毛玻璃胶囊视图
│       └── MainDashboardView.swift# 主程序详情、权限检测与位置微调界面
└── scripts/
    └── build_app.sh               # Release 编译、打包与签名脚本
```
