# VelaDesk

**把一个窗口交给智能体，桌面留给自己。**

[English](README.md) · [使用手册](docs/guide.md) · [实测数据](docs/benchmarks/README.md) · [版本记录](CHANGELOG.md)

你正在写一段文字，智能体在另一个窗口里核对表单。它按下按钮，确认结果。你的光标还在原处，刚才那句话也顺手写完了。

这就是我们做 VelaDesk 的起点。它在 Mac 上运行，通过 MCP 把操作范围缩小到具体窗口。我们的目标是让 **使用体验、速度和精准度超越市面上绝大多数 Computer Use 项目**。我们用三个问题检验每一次改进。它会打断你吗？要等多久才动手？五扇一样的窗口，它能点对哪一扇？

![多窗口切换、虚拟光标与手动接管](docs/media/veladesk.gif)

*本机实录 · [原速视频](docs/media/demo.mp4) · [复现演示](Acceptance/WindowBench/README.md)*

## 少打断，少等待，点得准

- **你切走，预览也跟着隐藏。** 画中画默认跟随调用客户端，支持后台操作的控件无需移动真实鼠标。最多预览五个窗口，点击后排卡片切换预览，点击前排卡片直接进入对应窗口。
- **把确定的步骤一次交代清楚。** 一次调用最多执行 16 步。先核对当前状态，再点击，最后检查结果。遇到重名控件或状态不符就停下来。
- **验证真正发生的变化。** 我们让五个同名窗口重叠，每个窗口放一颗相同的按钮。Hermes 和 Claude Code 共跑六轮，六次都只让 A 窗口加一，其余四个保持原值。其中五轮只调用了一次电脑工具。

| 客户端 | 0.5.0 首次变化 | 0.6.0 首次变化 | 耗时缩短 |
| --- | ---: | ---: | ---: |
| Hermes | 17.059 秒 | 9.598 秒 | 43.7% |
| Claude Code | 23.979 秒 | 14.787 秒 | 38.3% |

计时从启动客户端到窗口计数首次变化，包含模型等待。每个客户端旧版测一次，新版取三次中位数。数据来自同一台 Mac 上的版本对比。[逐轮数据与 Antigravity 跨窗测试](docs/benchmarks/README.md)

## 本地运行

准备 macOS 13 或更高版本和 Swift 6 工具链。在仓库根目录运行以下命令。应用保留原有的 Computer Use.app 名称，方便现有客户端继续连接。

```sh
bash Scripts/package-app.sh
open "dist/Computer Use.app"
```

1. 在 **Permissions** 授予屏幕录制和辅助功能权限，按系统提示重新打开应用。
2. 在 **Connections** 选择客户端和权限范围，创建配对，将生成的配置填入客户端。只看窗口可选观察权限，点击需要控制权限。
3. 让智能体列出窗口，先选一个测试窗口。需要中止时，在画中画或主应用点击 **Stop**。

[Hermes](Integrations/hermes.md) · [Claude Code](Integrations/claude-code-cc-switch.md) · [Antigravity](Integrations/antigravity.md) · [DeepSeek Harness](Integrations/dsh.md)

## 第一个任务

假设 Demo 应用提供下列辅助功能标签，把这段参数交给 `computer_run`。每个新任务使用新的请求编号。有多个匹配窗口时，把 `app` 换成明确的数字 `window_id`。

```json
{
  "request_id": "demo-01",
  "app": "Demo",
  "steps": [
    { "expect": "Ready" },
    { "click": "Start" },
    { "expect": "Running" }
  ]
}
```

服务默认只监听本机。配对客户端可能向模型服务发送截图或文字，请保管好令牌。部分应用需要前台操作，隔离的 WebKit 标签页也有独立的登录状态。

[源码](Sources) · [回归测试](Tests) · [构建脚本](Scripts) · [贡献指南](CONTRIBUTING.md) · [安全说明](SECURITY.md)
