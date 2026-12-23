[![VelaDesk · macOS Computer Use](docs/media/hero.gif)](docs/media/demo.mp4)

[English](README.md) · [完整演示](docs/media/demo.mp4) · [上手实验](docs/lab.md) · [工具手册](docs/guide.md) · [测试数据](docs/benchmarks/README.md)

# 把一个窗口交给智能体，桌面留给自己。

> **项目方自评 · 截至 2026 年 12 月 23 日**
>
> 在 Mac 上切换多个窗口、后台操作和随时接管时，我们认为 VelaDesk 的体验已可媲美 **ChatGPT 的 Computer Use**，综合使用体验、操作速度与定位精准度，优于大多数厂商的同类产品。
>
> 这项判断尚未经过跨厂商同条件测试。[已公布的实测数据](docs/benchmarks/README.md)仅比较 VelaDesk 的两个版本。

你在写报告，智能体在另一扇窗口里核对表单。它按下按钮、检查结果。你刚才写到一半的那句话，手不用离开键盘就能接着写。

**VelaDesk** 是运行在 Mac 上的窗口控制应用。它通过本机 MCP 服务连接智能体，把截图、虚拟光标和操作目标绑定到具体窗口。遇到需要你判断的内容，点一下预览就能接手。

## 看它怎么工作

| 01　虚拟光标与切窗 | 02　把预览移出视线 |
| :--- | :--- |
| ![窗口 A 点击后切到窗口 B](docs/media/switch.gif) | ![拖动整组预览再移回](docs/media/drag.gif) |
| 看 A 的计数从 0 到 1，再看青色 B 移到前排。点后排换目标，点前排进入对应窗口。 | 拖动时整组跟随，松手默认吸附到最近的角落。按住 Option 可以自由放置。 |
| **03　放大检查细节** | **04　桌面与网页来回切换** |
| ![从菜单放大并还原](docs/media/zoom.gif) | ![从原生窗口切换至 WebKit 再返回](docs/media/web.gif) |
| 从菜单放大预览，看清输入框再还原。切到其他应用时，预览默认随调用端隐藏。 | 深色窗口是 AppKit，白色窗口是 WebKit。看光标切到网页，再回来画线。此段来自 0.5.0。 |

[观看 0.6.0 原速实录](docs/media/demo.mp4) · [观看 0.5.0 跨应用实录](docs/media/web-050.mp4) · [完整循环动图](docs/media/veladesk.gif)

**[离线演示厅](docs/watch.html)**　下载完整仓库，打开 `docs/watch.html`，可任选六个章节、暂停逐段观察、切换中英文说明。无需安装应用或授予桌面权限。首页横幅把录屏中的实际窗口合成到品牌背景上，四段演示均为实录裁剪。

## 五扇同名窗口，只有一扇可以变

五个窗口重叠，标题相同，按钮都叫 `Count +1`。任务只有一句话，确认 A 为零，让它加一，检查其他四个窗口有没有被误点。

| 客户端 | 实际任务 | 独立计数器结果 |
| :--- | :--- | :--- |
| Hermes | 三轮，每轮按一次 A | 三轮均为 **1 · 0 · 0 · 0 · 0** |
| Claude Code | 相同条件再跑三轮 | 三轮均为 **1 · 0 · 0 · 0 · 0** |
| Antigravity | 一次调用完成七步，从 A 去 B 点按后返回 A | **0 · 1 · 0 · 0 · 0** |

前六轮里，五轮只调用一次电脑工具。Antigravity 单独测试了跨窗口操作，未计入下方速度比较。

### 等多久才能看到第一步？

![从客户端启动到窗口第一次变化，Hermes 耗时缩短 43.7%，Claude Code 缩短 38.3%](docs/media/timing.svg)

计时从客户端进程启动开始，包含模型响应和工具发现。旧版每端测一次，新版每端测三次取中位数。两端的电脑工具调用次数分别从 4 次和 6 次降到中位数 1 次。样本来自同一台 Mac，不同模型、网络和应用会改变等待时间。

欢迎用相同任务复测，记录从发出指令到第一次可见变化的时间，以及每个窗口的最终计数。

[测试方法](docs/benchmarks/README.md) · [逐轮数据](docs/benchmarks/0.6.0.json) · [窗口和网页测试记录](docs/benchmarks/scenarios.json)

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

## 让智能体一次完成三步

先按[实验指南](docs/lab.md)打开测试窗口。假设你确认了 A 的窗口编号为 42，把下面的参数交给 `computer_run`。实际运行时换成你自己的窗口编号和新的请求编号。

```json
{
  "request_id": "count-a-001",
  "window_id": 42,
  "steps": [
    { "expect": "Window A 0 / 0" },
    { "click": "Count +1" },
    { "expect": "Window A 1 / 0" }
  ]
}
```

状态不符就停止。第一步失败时不会发送点击，最后一步失败时之前的点击可能已生效，先查看现场再决定下一步。一次计划最多 16 步，支持读取标签、填入文字、切换授权窗口。需要探索时用 `computer_observe` 同时获取画面和辅助功能元素。

## 哪些场景适合后台操作？

| 场景 | 选择 | 需要留意 |
| :--- | :--- | :--- |
| 确定的按钮和表单 | 精确标签与窗口编号 | 每步重新查找控件，遇到歧义停止 |
| 画布与自绘控件 | 当前截图的像素与 `frame_id` | 图像过期要重新观察，缩放后仍用原图坐标 |
| 隔离网页 | `computer_browser` 最多五个 WebKit 标签 | 不继承 Chrome 或 Edge 登录态，关闭会话清除临时数据 |
| 需要人工判断 | 点前排预览接管，或按 Stop | 部分应用需要前台权限，停止无法撤销已发生的输入 |

**后台网页实测**　在调用端位于前台和后台的两轮测试里，各执行 60 次工具调用。两轮都未观察到前台切换或真实鼠标移动。测试覆盖中文输入、复选框、嵌套滚动、开放式 Shadow DOM、切换标签和拒绝过期引用。

## 信任与边界

服务默认监听本机 `127.0.0.1:8765/mcp`，同一时间只允许一个智能体控制桌面。观察权限也能看到截图，连接的客户端可能向模型提供商发送内容。先用合成测试数据，按需授权，妥善保管配对令牌。

[源码](Sources) · [测试](Tests) · [客户端](Integrations) · [构建脚本](Scripts) · [贡献指南](CONTRIBUTING.md) · [版本记录](CHANGELOG.md) · [安全说明](SECURITY.md)
