# PointTalk

**中文** | [English](#english)

边说话边用鼠标指，PointTalk 把你说的话和你指着的界面元素整理成一条结构化消息，粘贴进任何 AI 的对话框就能用。

## 解决什么问题

让 AI 改界面、查问题时，最难的是说清楚「哪里」：

- 打字描述位置又慢又容易歧义：「右上角那个按钮」「第二个卡片下面那行字」。
- 截图要自己框、自己标，还很费 token，AI 也不一定看得准你指的是哪块。

用 PointTalk，你只要像跟同事说话一样，一边指一边说「把**这个**改成蓝色，**这个**去掉」。录完，每个「这个」都对应到了你当时指着的具体元素。

## 怎么用

1. 轻点一下**右 Option** 开始录音，光标旁出现小红点。
2. 边说边指。光标下的元素会实时出现**蓝框**和名字（如「按钮 · 全部 51」），你能看到它认的是哪一块。
3. 说「这个 / 那个 / 这里」的瞬间，当前元素自动锁定成**红框 ①②③**。
4. 需要调整时：
   - **⌃ + 滚轮**：框太小或太大，上滚选更大的一层，下滚选更小的。
   - **⌃ + 点击**：手动锁定一个元素。
   - **⌃ + 拖动**：框选一块区域，适合图片、图表这类没有元素可选的地方。
   - **鼠标中键 / 侧键**：在当前位置打点。
5. 再轻点一下**右 Option** 结束（Esc 取消）。本机转文字、对齐，整理好的消息会**复制到剪贴板**。
6. 在任何 AI 的对话框里 **⌘V 粘贴**，确认后发送。如果装了 Claude 桌面版，PointTalk 默认会自动切过去帮你粘贴；平时用别的 AI，可以在菜单栏关掉「松开后自动填进 Claude 输入框」。

## 发给 AI 的是什么

消息是纯文本：原话加编号，后面每个编号一行 JSON，写明它指的是哪个界面元素。例如：

````text
【语音+指点】把这个①改成蓝色，这个②去掉

编号对应的界面元素（rect 是屏幕坐标 x,y,宽,高；basis 是怎么确定的）：
```json
{"n":"①","said":"这个","at":"1.2s","clause":"把这个改成蓝色","basis":"说“这个”时自动锁定","target":{"app":"Safari","window":"抖音收藏 · 工作台","url":"http://localhost:8791/index.html","role":"按钮","text":"全部 51","inside":"筛选栏","selector":"main.work div.chips button.chip.active","rect":[218,190,96,32]},"confidence":"较高"}
{"n":"②","said":"这个","at":"3.4s","clause":"这个去掉","basis":"⌃点选（确定）","target":{"app":"Safari","role":"搜索框","text":"搜索标题","selector":"header.top input#search","rect":[860,130,300,36]},"confidence":"高"}
```
请结合原话判断每个编号实际指的是什么；拿不准就直接问我。
````

每个编号包含：

| 字段 | 含义 |
|---|---|
| `said` / `at` / `clause` | 说的哪个词、第几秒、所在的那句话 |
| `basis` / `confidence` | 怎么确定的（自动锁定、⌃点选、⌃框选、光标停留推测）和可信度 |
| `app` / `window` / `url` | 哪个程序、哪个窗口、哪个网页 |
| `role` / `text` / `inside` | 元素类型、上面的文字、位于哪个区域里 |
| `selector` | 网页元素的 CSS 定位路径，可以直接拿去代码里搜（已过滤 Tailwind 工具类和自动生成的 id） |
| `rect` | 屏幕位置 |
| `boxText` | 框选区域里本机识别出的文字 |
| `image` | 标注截图的本地路径，只在说到外观（颜色、布局等）或元素信息不足时才有 |

**为什么用结构化文字而不是截图**：每个编号大约 100–200 token，一张整屏截图约 1,400 token。普通的「指着按钮说话」场景，比全靠截图省 80–90%，AI 也不用猜你指的是图里哪一块。

## 能配合哪些 AI

- **任何对话框都能粘贴**：Claude、ChatGPT、DeepSeek、Gemini、豆包、Kimi……结构化文字部分在哪里都能用。
- **能读本机文件的 AI 工具效果最好**：例如 Claude Code、Cursor、Codex 这类编程助手，可以按 `image` 路径自己打开截图，按 `selector` 去代码里找对应位置。
- **网页版 AI 读不到本机路径**：消息里带 `image` 时，需要你自己把对应截图拖进对话框。图片都在 `~/PointTalk/captures/<时间>/` 里。

## 识别准确度：常用词表

`~/PointTalk/常用词.txt`（菜单栏 →「编辑常用词表」），一行一个词：

- 读音相同的会自动纠正，例如「迷你Max」→ MiniMax。录音时屏幕上出现过的文字也会参与纠正。
- 读音不像的，在等号后面写上它常被听成什么：`Obsidian = NCT, 欧比斯点`。

## 安装与构建

需要 macOS 14+、Apple Silicon、Xcode 命令行工具：

```bash
./build.sh
```

会编译并安装到 `~/Applications/PointTalk.app`。首次运行需在「系统设置 → 隐私与安全性」里授予：**辅助功能、麦克风、语音识别、屏幕录制**。

build.sh 会优先用本机的本地签名证书签名，重新编译后权限不丢；没有证书时改用临时签名，重新编译后需要重新授权。

## 隐私

语音识别、元素读取、文字识别全部在本机离线完成，PointTalk 不联网。内容只有在你粘贴给 AI 时才会发出去。

---

<a id="english"></a>

# PointTalk

[中文](#pointtalk) | **English**

Talk and point at the same time. PointTalk turns what you say, plus the on-screen elements you point at, into one structured message you can paste into any AI chat.

## The problem it solves

When you ask an AI to change a UI or investigate a bug, the hardest part is saying *where*:

- Typing out locations is slow and ambiguous: "the button in the top right", "the line under the second card".
- Screenshots need cropping and marking, cost a lot of tokens, and the AI still has to guess which part you mean.

With PointTalk you just talk the way you would to a colleague, pointing as you go: "make **this** blue, remove **this**". When you finish, every "this" is tied to the exact element you were pointing at.

## How to use it

1. Tap **Right Option** to start recording. A small red dot appears next to the cursor.
2. Talk and point. The element under the cursor gets a live **blue outline** with its name (e.g. "Button · All 51"), so you can see what PointTalk thinks you mean.
3. The moment you say "this / that / here" (这个 / 那个 / 这里), the current element is locked as a **red box ①②③**.
4. To adjust:
   - **⌃ + scroll**: the box is too small or too big — scroll up for a larger level, down for a smaller one.
   - **⌃ + click**: lock an element by hand.
   - **⌃ + drag**: box-select an area, useful for images, charts and other places with no selectable element.
   - **Middle / side mouse button**: drop a marker at the cursor.
5. Tap **Right Option** again to stop (Esc cancels). Speech is transcribed and aligned on your Mac, and the finished message is **copied to the clipboard**.
6. **Paste with ⌘V** into any AI chat and send. If the Claude desktop app is installed, PointTalk switches to it and pastes for you by default; if you mostly use another AI, turn off "松开后自动填进 Claude 输入框" (auto-fill Claude) in the menu bar.

## What the AI receives

Plain text: your words with numbers inserted, followed by one line of JSON per number describing the element it refers to. For example:

````text
【语音+指点】把这个①改成蓝色，这个②去掉

编号对应的界面元素（rect 是屏幕坐标 x,y,宽,高；basis 是怎么确定的）：
```json
{"n":"①","said":"这个","at":"1.2s","clause":"把这个改成蓝色","basis":"说“这个”时自动锁定","target":{"app":"Safari","window":"抖音收藏 · 工作台","url":"http://localhost:8791/index.html","role":"按钮","text":"全部 51","inside":"筛选栏","selector":"main.work div.chips button.chip.active","rect":[218,190,96,32]},"confidence":"较高"}
{"n":"②","said":"这个","at":"3.4s","clause":"这个去掉","basis":"⌃点选（确定）","target":{"app":"Safari","role":"搜索框","text":"搜索标题","selector":"header.top input#search","rect":[860,130,300,36]},"confidence":"高"}
```
请结合原话判断每个编号实际指的是什么；拿不准就直接问我。
````

(The current version speaks Chinese: the labels and recognizer are Chinese, while the field names are English.)

Each numbered reference contains:

| Field | Meaning |
|---|---|
| `said` / `at` / `clause` | which word you said, when, and the sentence around it |
| `basis` / `confidence` | how it was resolved (auto-lock, ⌃ click, ⌃ box, inferred from where the cursor rested) and how sure it is |
| `app` / `window` / `url` | which app, window and web page |
| `role` / `text` / `inside` | element type, its text, and the region it sits in |
| `selector` | CSS path for web elements, ready to search for in your code (Tailwind utility classes and auto-generated ids removed) |
| `rect` | position on screen |
| `boxText` | text recognized on-device inside a box selection |
| `image` | local path to an annotated screenshot — only when you talk about appearance (color, layout…) or the element info is too thin |

**Why structured text instead of screenshots:** each reference is about 100–200 tokens, while one full-screen screenshot is about 1,400. For everyday "point at a button and talk" requests that is 80–90% fewer tokens than screenshots alone, and the AI no longer has to guess which part of an image you mean.

## Which AIs it works with

- **Any chat box**: Claude, ChatGPT, DeepSeek, Gemini, and others. The structured text works everywhere.
- **Best with AI tools that can read local files**, such as coding assistants like Claude Code, Cursor or Codex: they can open the screenshot at the `image` path themselves and search your code for the `selector`.
- **Web chat AIs can't open local paths**: when a message has an `image` field, drag that screenshot into the chat yourself. Images live in `~/PointTalk/captures/<timestamp>/`.

## Recognition accuracy: vocabulary list

`~/PointTalk/常用词.txt` (menu bar → "编辑常用词表"), one word per line:

- Sound-alike mishearings are corrected automatically, e.g. "迷你Max" → MiniMax. Text seen on screen during the recording is used too.
- For mishearings that don't sound alike, list them after an equals sign: `Obsidian = NCT, 欧比斯点`.

## Install and build

Requires macOS 14+, Apple Silicon and the Xcode command line tools:

```bash
./build.sh
```

This builds and installs `~/Applications/PointTalk.app`. On first launch, grant **Accessibility, Microphone, Speech Recognition and Screen Recording** in System Settings → Privacy & Security.

build.sh signs with a local signing certificate if one exists on the Mac, so permissions survive rebuilds; otherwise it falls back to ad-hoc signing and you will need to grant permissions again after each rebuild.

## Privacy

Speech recognition, element reading and text recognition all run offline on your Mac; PointTalk makes no network requests. Nothing leaves your machine until you paste it into an AI.
