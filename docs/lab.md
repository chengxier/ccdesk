# Window Bench · 五窗实验

[中文主页](../README.zh-CN.md) · [English home](../README.md) · [Fixture internals](../Acceptance/WindowBench/README.md)

## 先看实录 · Watch first

下载并解压整个仓库后，双击 `docs/watch.html`。播放器与两段视频需要保留相对目录结构。仓库网页上可直接打开 [0.6.0 视频](media/demo.mp4) 和 [0.5.0 视频](media/web-050.mp4)。

After cloning, open `docs/watch.html` in a local browser. Keep the adjacent media folder. The player loads local recordings only. The clips are silent. The timecodes below refer to their respective source files.

| Version | Start | 看哪里 | What to watch |
| --- | ---: | --- | --- |
| 0.6.0 | 00:00 | 窗口 A 计数与 B 切入 | A increments before B moves forward |
| 0.6.0 | 00:02.9 | 整组卡片的移动 | The whole preview moves out and back |
| 0.6.0 | 00:05.9 | 菜单缩放 | Enlarge and return to compact view |
| 0.6.0 | 00:08.95 | 五个不同颜色的窗口 | Follow the active letter across the stack |
| 0.5.0 | 00:00 | 原生窗口和网页互切 | AppKit to WebKit and back |
| 0.5.0 | 00:04.1 | 画布中的线条 | The drag draws inside the target |

## 启动实验 · Start the fixture

请先按主页说明构建应用并配对。使用测试桌面，关闭旧的 Window Bench 实例。从仓库根目录执行。脚本只编译实验窗口，最后一行启动五个同名窗口。

Build the app and pair a client as described on the homepage. Use a test desktop and quit any existing Window Bench instance. From the repository root, build the fixture and launch five windows.

```sh
out="$(mktemp -d /tmp/veladesk.XXXXXX)"
bash Acceptance/WindowBench/build.sh "$out" --demo
open -g "$out/Window Bench.app" --args "$out" --five
```

After launch, inspect the window IDs and current counters. Repeat this command after each run. Only the fixture reads and writes these local observations. Its state file also includes recent foreground process IDs and pointer samples. Keep it private.

启动后和每次操作后分别执行下面的命令。只看输出的窗口编号和计数，原始文件还包含最近的前台进程编号与鼠标采样，请勿上传。

```sh
python3 - "$out/state.json" <<'PY'
import json, sys
for w in json.load(open(sys.argv[1]))["windows"]:
    print(w["name"], w["id"], w["count"], w["hits"])
PY
```

## 三轮验收 · Three independent checks

### 01　目标歧义 · Ambiguity

只提供应用名 Window Bench，让客户端读取标签。如果五个窗口都可见，应拒绝猜测。核对五个计数仍为 0。若只看见一个窗口，先检查权限和窗口可见性。

Ask the client to read labels using the app name alone. With five visible matches, the run should reject ambiguity. Confirm five zero counters. If only one match appears, check permissions and visibility.

```json
{"request_id":"lab-ambiguous-01","app":"Window Bench","steps":[{"read":true}]}
```

### 02　跨窗口读写 · Cross-window verification

把 42 和 43 分别换成 A、B 的实际编号。仅授权本次测试用的窗口。通过已配对客户端调用 `computer_run`。预期 A → B → A，只有 B 加一。

Replace 42 and 43 with the IDs of A and B. Use a control pairing for the fixture. Submit the following to `computer_run`. The last check proves A kept its value. Use the independent counters to check C through E as well.

```json
{
  "request_id": "lab-switch-01",
  "window_id": 42,
  "steps": [
    {"expect":"Window A 0 / 0"},
    {"window_id":43},
    {"expect":"Window B 0 / 0"},
    {"click":"Count +1"},
    {"expect":"Window B 1 / 0"},
    {"window_id":42},
    {"expect":"Window A 0 / 0"}
  ]
}
```

### 03　故意给出错误条件 · Fail safely

B 现在为 1。仍要求它从 0 开始，使用新的请求编号。检查第一步失败、未发出点击，B 仍为 1。不要对真实业务窗口做这个实验。

With B already at one, require zero and supply a new ID. Expect a failed first check, no attempted input and B still at one. Keep this experiment inside Window Bench.

```json
{"request_id":"lab-stop-01","window_id":43,"steps":[{"expect":"Window B 0 / 0"},{"click":"Count +1"}]}
```

## 读懂结果 · Interpret the result

[Selected receipts](benchmarks/scenarios.json) include an independent seven-step run that started with A at **two**, a text replacement, a rejected precondition and an ambiguous window. Window IDs in that file use A and B aliases. The measured milliseconds cover tool execution only. The [CLI data](benchmarks/README.md) includes model and client time.

[实测记录](benchmarks/scenarios.json)中的七步实验起始值为 A 等于 **2**，与本页从零开始的练习不同。编号已映射成 A 和 B。工具耗时不含客户端启动和模型等待，请与首页的端到端时间分开阅读。

Quit Window Bench when finished and remove only the temporary folder printed by `echo "$out"` after inspecting it. See [the recording harness](../Acceptance/WindowBench/README.md) for more tests.

结束后退出 Window Bench，确认 `echo "$out"` 的输出再清理本次临时目录。其他实验见[录制脚本说明](../Acceptance/WindowBench/README.md)。
