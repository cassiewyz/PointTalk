# PointTalk — 边说边指，告诉 AI 改哪里 | Talk & point to tell AI what to change

**中文** | [English](#english)

**PointTalk 是一个 macOS 小工具，给用 AI 写代码、改界面的人用。** 你一边说话一边用鼠标指，它把你说的话和你指着的界面元素（按钮、文字、网页元素的 CSS 定位路径）整理成一条结构化提示词。录完 ⌘V，就能粘贴进 Claude Code、Cursor、ChatGPT、DeepSeek 或任何 AI 的对话框。

- 不用再打字描述「右上角那个按钮」，也不用自己截图、画框。
- 比全靠截图省 80–90% 的 token，AI 也不用猜你指的是图里哪一块。
- 支持中文和英文；语音识别、元素读取全部在本机离线完成，免费、开源。

**[⬇ 下载 PointTalk.app](https://github.com/cassiewyz/PointTalk/releases/latest)** · [消息格式说明](FORMAT.md) · [常见问题](#常见问题)

## 解决什么问题

让 AI 改界面、查问题时，最难的是说清楚「哪里」：

- 打字描述位置又慢又容易歧义：「右上角那个按钮」「第二个卡片下面那行字」。
- 截图要自己框、自己标，还很费 token，AI 也不一定看得准你指的是哪块。

用 PointTalk，你只要像跟同事说话一样，一边指一边说「把**这个**改成蓝色，**这个**去掉」。录完，每个「这个」都对应到了你当时指着的具体元素。

## 下载安装

1. 到 [Releases](https://github.com/cassiewyz/PointTalk/releases/latest) 下载 `PointTalk.zip`，解压后把 `PointTalk.app` 拖进「应用程序」文件夹。
2. 第一次打开会提示「无法验证开发者」（没有付费的苹果开发者签名）：打开 **系统设置 → 隐私与安全性**，在页面下方点 **「仍要打开」**。
   也可以在终端运行：`xattr -dr com.apple.quarantine /Applications/PointTalk.app`
3. 按提示授予 **辅助功能、麦克风、语音识别、屏幕录制** 四项权限。PointTalk 窗口里能看到每项是否已打开。
4. 在菜单栏「语言 / Language」选择中文或 English，界面、语音识别和发给 AI 的说明文字会一起切换（默认跟随系统语言）。语音识别用的是 macOS 自带的离线模型：如果提示没有模型，到 **系统设置 → 键盘 → 听写** 打开听写并选择对应语言，等它下载完。

要求：macOS 14 及以上、Apple Silicon（M 系列芯片）。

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

完整字段定义见 [FORMAT.md](FORMAT.md)。

## 能配合哪些 AI

- **任何对话框都能粘贴**：Claude、ChatGPT、DeepSeek、Gemini、豆包、Kimi……结构化文字部分在哪里都能用。
- **能读本机文件的 AI 工具效果最好**：例如 Claude Code、Cursor、Codex 这类编程助手，可以按 `image` 路径自己打开截图，按 `selector` 去代码里找对应位置。
- **网页版 AI 读不到本机路径**：消息里带 `image` 时，需要你自己把对应截图拖进对话框。图片都在 `~/PointTalk/captures/<时间>/` 里。

## 识别准确度：常用词表

`~/PointTalk/常用词.txt`（菜单栏 →「编辑常用词表」），一行一个词：

- 读音相同的会自动纠正，例如「迷你Max」→ MiniMax。录音时屏幕上出现过的文字也会参与纠正。
- 读音不像的，在等号后面写上它常被听成什么：`Obsidian = NCT, 欧比斯点`。

## 常见问题

### 怎么让 AI 知道我指的是哪个按钮？
录音时把光标停在那个按钮上说「这个」，PointTalk 会把按钮的名字、文字、所在窗口和网页、CSS 定位路径一起写进消息。AI 收到的是明确的元素信息，不用再从截图里猜。

### 能配合 Claude Code、Cursor、ChatGPT 用吗？
能。消息是纯文本，复制到剪贴板后粘贴进任何 AI 对话框都可以。能读本机文件的编程助手（Claude Code、Cursor、Codex）效果最好：它们能按 `selector` 直接在代码里找到对应位置。

### 和普通语音输入有什么区别？
普通语音输入只把话转成文字。PointTalk 还会记录你说「这个」时鼠标指着什么，把每个「这个」换成具体的界面元素。

### 比截图省多少 token？
每个编号的结构化信息大约 100–200 token，一张整屏截图约 1,400 token。普通的「指着按钮说话」场景能省 80–90%。说到颜色、布局等外观问题时，仍会附一张局部放大图。

### 免费吗？需要联网吗？会上传我的录音吗？
免费开源（MIT 许可证）。语音识别、元素读取、文字识别都在本机离线完成，PointTalk 不联网。内容只有在你自己粘贴给 AI 时才会发出去。

### 支持英文吗？支持 Windows 吗？
支持中文和英文：菜单栏「语言 / Language」切换，界面、语音识别和发给 AI 的说明文字一起切换；中文模式下夹着说英文单词也能识别，「this / that one / here」和「这个 / 那个 / 这里」两种说法都能触发锁定。目前只支持 macOS 14+ 和 Apple Silicon，不支持 Windows。

### 在网页、桌面 App 里都能用吗？
都能。它读的是 macOS 的辅助功能信息：Safari、Chrome、Electron 应用（包括 Claude 桌面版、VS Code、Obsidian）和大部分原生 App 都支持。读不到元素的地方（画布、游戏、图片）会自动附截图，也可以用 ⌃ 拖动框选。

## 从源码构建

需要 Xcode 命令行工具：

```bash
./build.sh
```

会编译并安装到 `~/Applications/PointTalk.app`。build.sh 会优先用本机的本地签名证书签名，重新编译后权限不丢；没有证书时改用临时签名，重新编译后需要重新授权。给 AI 编程助手的说明见 [AGENTS.md](AGENTS.md)。

## 许可证

[MIT](LICENSE)

---

<a id="english"></a>

# PointTalk — Talk & point to tell AI what to change

[中文](#pointtalk--边说边指告诉-ai-改哪里--talk--point-to-tell-ai-what-to-change) | **English**

**PointTalk is a macOS tool for people who build and edit UIs with AI (vibe coding).** Speak while pointing with your mouse, and it turns your words plus the UI elements you point at (buttons, text, CSS selectors for web elements) into one structured prompt. When you finish, press ⌘V to paste it into Claude Code, Cursor, ChatGPT, DeepSeek or any other AI chat.

- No more typing "the button in the top right", no more cropping and marking screenshots.
- 80–90% fewer tokens than screenshots alone, and the AI no longer guesses which part of an image you mean.
- Works in English and Chinese; speech recognition and element reading run offline on your Mac. Free and open source.

**[⬇ Download PointTalk.app](https://github.com/cassiewyz/PointTalk/releases/latest)** · [Message format](FORMAT.md) · [FAQ](#faq)

## The problem it solves

When you ask an AI to change a UI or investigate a bug, the hardest part is saying *where*:

- Typing out locations is slow and ambiguous: "the button in the top right", "the line under the second card".
- Screenshots need cropping and marking, cost a lot of tokens, and the AI still has to guess which part you mean.

With PointTalk you just talk the way you would to a colleague, pointing as you go: "make **this** blue, remove **this**". When you finish, every "this" is tied to the exact element you were pointing at.

## Download and install

1. Download `PointTalk.zip` from [Releases](https://github.com/cassiewyz/PointTalk/releases/latest), unzip it and drag `PointTalk.app` into Applications.
2. The first launch says the developer cannot be verified (the app has no paid Apple Developer signature). Open **System Settings → Privacy & Security** and click **Open Anyway** near the bottom.
   Or run in Terminal: `xattr -dr com.apple.quarantine /Applications/PointTalk.app`
3. Grant the four permissions it asks for: **Accessibility, Microphone, Speech Recognition, Screen Recording**. The PointTalk window shows which ones are on.
4. Pick English or 中文 under **语言 / Language** in the menu bar; the interface, speech recognition and the message text switch together (the default follows your system language). Speech recognition uses macOS's built-in offline model: if it reports the model is missing, turn on Dictation in that language in **System Settings → Keyboard → Dictation** and wait for the download.

Requires macOS 14+ on Apple Silicon.

## How to use it

1. Tap **Right Option** to start recording. A small red dot appears next to the cursor.
2. Talk and point. The element under the cursor gets a live **blue outline** with its name (e.g. "Button · All 51"), so you can see what PointTalk thinks you mean.
3. The moment you say "this / that one / here", the current element is locked as a **red box ①②③**.
4. To adjust:
   - **⌃ + scroll**: the box is too small or too big — scroll up for a larger level, down for a smaller one.
   - **⌃ + click**: lock an element by hand.
   - **⌃ + drag**: box-select an area, useful for images, charts and other places with no selectable element.
   - **Middle / side mouse button**: drop a marker at the cursor.
5. Tap **Right Option** again to stop (Esc cancels). Speech is transcribed and aligned on your Mac, and the finished message is **copied to the clipboard**.
6. **Paste with ⌘V** into any AI chat and send. If the Claude desktop app is installed, PointTalk switches to it and pastes for you by default; if you mostly use another AI, turn off "Auto-fill Claude after recording" in the menu bar.

## What the AI receives

Plain text: your words with numbers inserted, followed by one line of JSON per number describing the element it refers to. For example:

````text
[Voice + pointing] make this① blue, remove this②

UI elements for each number (rect = screen x, y, width, height; basis = how it was determined):
```json
{"n":"①","said":"this","at":"1.2s","clause":"make this blue","basis":"auto-locked when you said “this”","target":{"app":"Safari","window":"My App","url":"http://localhost:3000/","role":"button","text":"All 51","inside":"Filters","selector":"main.work div.chips button.chip.active","rect":[218,190,96,32]},"confidence":"fairly high"}
{"n":"②","said":"this","at":"3.4s","clause":"remove this","basis":"⌃ click (certain)","target":{"app":"Safari","role":"search text field","text":"Search titles","selector":"header.top input#search","rect":[860,130,300,36]},"confidence":"high"}
```
Use what I said to work out what each number refers to; if you're unsure, just ask me.
````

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

Full field definitions: [FORMAT.md](FORMAT.md).

## Which AIs it works with

- **Any chat box**: Claude, ChatGPT, DeepSeek, Gemini, and others. The structured text works everywhere.
- **Best with AI tools that can read local files**, such as coding assistants like Claude Code, Cursor or Codex: they can open the screenshot at the `image` path themselves and search your code for the `selector`.
- **Web chat AIs can't open local paths**: when a message has an `image` field, drag that screenshot into the chat yourself. Images live in `~/PointTalk/captures/<timestamp>/`.

## Recognition accuracy: vocabulary list

`~/PointTalk/常用词.txt` (menu bar → "Edit vocabulary list"), one word per line:

- Sound-alike mishearings are corrected automatically, e.g. "迷你Max" → MiniMax. Text seen on screen during the recording is used too.
- For mishearings that don't sound alike, list them after an equals sign: `Obsidian = NCT, 欧比斯点`.

## FAQ

### How do I tell Claude Code (or Cursor, ChatGPT) which UI element to change?
Rest the cursor on the element and say "this" while recording. PointTalk writes the element's name, text, window, URL and CSS selector into the message, so the AI gets an exact target instead of guessing from a screenshot.

### Does it work with Claude Code, Cursor and ChatGPT?
Yes. The message is plain text on your clipboard, so it pastes into any AI chat. Coding assistants that can read local files (Claude Code, Cursor, Codex) work best, because they can search your code for the `selector`.

### How is it different from voice dictation?
Dictation only turns speech into text. PointTalk also records what your mouse was pointing at when you said "this", and replaces each "this" with a concrete UI element.

### How many tokens does it save compared with screenshots?
Each reference is about 100–200 tokens, versus about 1,400 for one full-screen screenshot — 80–90% fewer for everyday "point at a button and talk" requests. For appearance questions (color, layout) it still attaches one zoomed crop.

### Is it free? Does it need the internet? Does it upload my recordings?
Free and open source (MIT). Speech recognition, element reading and text recognition all run offline; PointTalk makes no network requests. Nothing leaves your Mac until you paste it into an AI yourself.

### Does it support English? Windows?
English and Chinese are both supported: switch under 语言 / Language in the menu bar, and the interface, speech recognition and message text change together. Both "this / that one / here" and "这个 / 那个 / 这里" trigger a lock. It runs on macOS 14+ with Apple Silicon only; there is no Windows version.

### Does it work in browsers and desktop apps?
Yes. It reads macOS accessibility information, which covers Safari, Chrome, Electron apps (including the Claude desktop app, VS Code and Obsidian) and most native apps. Where no element can be read (canvases, games, images) it attaches a screenshot automatically, or you can ⌃-drag a box.

## Build from source

Requires the Xcode command line tools:

```bash
./build.sh
```

This builds and installs `~/Applications/PointTalk.app`. build.sh signs with a local signing certificate if one exists on the Mac, so permissions survive rebuilds; otherwise it falls back to ad-hoc signing and you will need to grant permissions again after each rebuild. Notes for AI coding agents: [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
