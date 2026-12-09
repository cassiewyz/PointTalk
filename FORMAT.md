# PointTalk message format / 消息格式

This is the exact text PointTalk copies to the clipboard after a recording, so AI tools and other programs can parse it reliably.
这里定义 PointTalk 录完后复制到剪贴板的消息格式，方便 AI 和其他程序可靠地读取。

JSON field names are always English. Human-readable values (`basis`, `confidence`, candidate `when`, the surrounding instructions) follow the app language: English or Chinese.
JSON 字段名始终是英文；`basis`、`confidence`、候选的 `when` 和前后说明文字跟随界面语言（中文或英文）。

## Message layout / 消息结构

```text
[Voice + pointing] <transcript, with ①②③ inserted after each "this"/"that one"/"here">

UI elements for each number (rect = screen x, y, width, height; basis = how it was determined):
```json
<one JSON object per line, one per numbered reference>
```
<one line about images, only if any reference has "image">
Use what I said to work out what each number refers to; if you're unsure, just ask me.
(All screenshots and the full record are in <folder>; usually not needed.)
```

The Chinese version uses `【语音+指点】` as the prefix and the same structure.
中文版以 `【语音+指点】` 开头，结构相同。

If nothing like "this" was said and nothing was selected by hand, there is one entry for where the cursor rested longest. If the cursor never stopped, the JSON block is omitted and only the transcript is sent.
如果没说「这个」也没手动选择，会给出一条「光标停留最久处」；光标一直没停过，就只发原话，没有 JSON 块。

## Reference object / 每个编号的对象

Every line in the JSON block is one object. Fields that have no value are omitted.
JSON 块里每行一个对象；没有值的字段直接省略。

| Field | Type | Meaning |
|---|---|---|
| `n` | string | Number shown in the transcript and on screen: `①`, `②`, … |
| `said` | string | The word that triggered it: `this`, `that one`, `这个`, `那个`, … Omitted for references made by hand without a matching word. |
| `at` | string | Time from the start of the recording, e.g. `"1.2s"`. |
| `clause` | string | The sentence around the word, split at punctuation. |
| `basis` | string | How the target was determined (see below). |
| `confidence` | string | `high` / `fairly high` / `medium` / `low` (中文：`高` / `较高` / `中` / `低`). |
| `target` | object | The UI element (see below). Present for auto-lock, ⌃ click, marker and rest-based references. |
| `nearbyText` | string | Text recognized on-device (OCR) around an element that has no text of its own. |
| `box` | `[x, y, w, h]` | Box selection in screen coordinates (⌃ drag only). |
| `boxText` | string | Text recognized on-device inside the box, lines joined with ` / `. |
| `under` | object | The element at the center of the box, same shape as `target`. |
| `candidates` | array | Only when nothing was locked: positions where the cursor rested around the word (see below). |
| `image` | string | Local path to an annotated, zoomed screenshot. Only present for appearance-related requests or when element info is too thin. |

### `basis` values

| English | 中文 | Meaning |
|---|---|---|
| `auto-locked when you said “this”` | `说“这个”时自动锁定` | Locked from live speech recognition at the moment the word was heard. |
| `⌃ click (certain)` | `⌃点选（确定）` | The user ⌃-clicked the element. |
| `⌃ box select (certain)` | `⌃框选（确定）` | The user ⌃-dragged a box. |
| `middle-click marker (certain)` | `中键打点（确定）` | The user pressed the middle/side mouse button. |
| `not locked; inferred from where the cursor rested` | `没锁定，按光标停留推测` | No lock matched; see `candidates`. |
| `where the cursor rested longest` | `整段话里光标停留最久处` | No "this" was said; the longest cursor rest is given. |

## Element object (`target`, `under`) / 元素对象

| Field | Type | Meaning |
|---|---|---|
| `app` | string | Application name, e.g. `Safari`, `Claude`. |
| `window` | string | Window title (clipped to 60 characters). |
| `url` | string | Page URL, for elements inside a web page. |
| `role` | string | Element type as macOS describes it, in the system language: `button`, `link`, `按钮`, … |
| `text` | string | The element's own title, label or value (clipped to 80 characters). |
| `contains` | string | For elements without their own text: the first few texts inside it, joined with ` / `. |
| `inside` | string | Text of the nearest ancestor that has text, e.g. a section or toolbar name. |
| `selector` | string | Web elements only: a CSS descendant selector built from up to 5 ancestors' tag/id/class, e.g. `main.work div.chips button.chip.active`. Tailwind-style utility classes and auto-generated ids (`_r_…`, `:r1:`, `radix-…`) are removed. Search your code for these class names. |
| `domId` / `domClass` | string | Raw DOM id / class list, only when no `selector` could be built. |
| `rect` | `[x, y, w, h]` | Element frame in global screen points; origin at the top-left of the main display. |

## Candidate object / 候选对象

Used only when nothing was locked for a word.

| Field | Type | Meaning |
|---|---|---|
| `id` | string | `a`, `b`, `c` |
| `when` | string | Time relation to the word, e.g. `resting here while saying it (for 1.2s)`, `rested here 0.4s before saying it (for 0.8s)`. |
| `target` | object | Element at that position, if one could be read. |
| `image` | string | Annotated screenshot path, when there are several candidates or no element. |

## Capture folder / 记录文件夹

Each recording is saved to `~/PointTalk/captures/<yyyyMMdd-HHmmss>/`:

| File | Content |
|---|---|
| `message.md` | The message above. |
| `refs.json` | The reference objects as a JSON array. |
| `N.png`, `N-zoom.png` | Annotated full screenshot and zoomed crop for reference N (`1a`, `1b`… for candidates). |
| `words.txt` | Recognized words with timestamps. |
| `cursor.txt` | Cursor track, rests, markers and locks. |
| `hints.txt` | Transcript corrections made and the vocabulary hints used. |
| `audio.caf` | The recording. |
| `过程/` | One screenshot per cursor rest, with `index.txt`. |
