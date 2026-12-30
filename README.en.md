![Hold and say it, then decide and it gets done: a group chat has 99+ new messages, ask "what do I need to do?", TapKite picks out 3 things, and three clicks book the table, find the photos and set a reminder](docs/images/hero.webp)

# TapKite

[简体中文](README.md) | **English**

TapKite is a macOS app: hold something on the screen, say a sentence or type a few words, and it does the work.

- **Hold a title bar** and say "靠左" (left) to move that window.
- **Hold an empty spot on the desktop** and say "打开日历" (open Calendar) to open apps or run system actions.
- **Hold a text field** and speak, and the text is typed in.
- **Hold with two fingers or the right button instead** to hand that spot to AI: rewrite the text in the field, or let an agent read files, go online and run commands until the job is done.

The first three do not go through AI. The fourth uses the Claude Code or Codex you are already signed in to on your Mac. TapKite does not ask for a separate API key.

> **The interface is in Chinese only**, and voice commands are recognized in Chinese. This page shows Chinese names with an English gloss.

**Hold and speak**: a capsule appears near your finger and shows what you say. With one finger it is black and white, for commands and dictation. With two fingers it is colored, and goes to AI.

![Two listening capsules: a black and white one reading "set the volume to thirty", and one with a colored outline reading "what do I need to do?"](docs/images/capsule.webp)

**Or type**: double-tap the left ⌘ to open the AI input box. Selected text and screenshots can come along.

![It finds what does not match: the AI input box carries 120 selected characters and a screenshot, with the text "check this passage against the numbers in the screenshot"; the result card lists 2 mismatches and offers to fix the document](docs/images/agent-check.webp)

**Results come as cards**: options to pick, actions to confirm and drafts to use, each with buttons you can click.

![It proposes, you decide: an upload fails in the terminal, a card offers two fixes, and you click one](docs/images/agent-fix.webp)

## Requirements

| You need | Notes |
|---|---|
| macOS 14 or later | Using your fingers on a Sidecar iPad needs macOS 27 and iPadOS 27 |
| A Mac with Apple silicon | Builds for arm64 only. Intel is not supported |
| Xcode command line tools with the macOS 26 SDK or later | Only needed if you build from source. If you don't have them, run `xcode-select --install` first. macOS 14 is the minimum for running the app; newer tools may require a newer system |
| Node.js, and Claude Code or Codex | Only for AI features. Claude Code needs Node.js 22 or later, Codex needs 20 or later, and you must be signed in to it on this Mac |

Also know before you install:

- It uses some undocumented system interfaces, so it cannot go on the App Store, and a system update may break some features. See [known limitations](docs/how-it-works.md#已知限制) (in Chinese).
- The interface is in Chinese only, and voice commands are recognized in Chinese.
- The background tidy-up is on by default: once you complete the guide, it hands recent conversations and other content to AI every day and writes a daily report and memories. You can turn it off on the welcome screen. See [Privacy](#privacy).

## Install

Download the DMG from the [release page](https://github.com/xhs-lab1327/TapKite/releases/latest), open it, and drag TapKite into Applications. It updates itself from then on.

Or build it from source:

```bash
git clone https://github.com/xhs-lab1327/TapKite.git
cd TapKite
./build.sh install     # build, install to ~/Applications, and launch
```

The adapters for AI features are downloaded from npm only when you click 准备本机服务 (Prepare Local Service).

1. On first launch, follow the guide: choose 按住说话 (hold to speak) or 按住打字 (hold to type), then grant permissions. Speaking needs **Microphone** and **Speech Recognition**. Controlling other apps needs **Accessibility**.
2. Try it on the practice desktop, or click 跳过练习 (Skip practice).
3. For AI: sign in to [Claude Code](https://claude.com/claude-code) or [Codex](https://github.com/openai/codex), then click 准备本机服务 (Prepare Local Service) in 设置 → AI 助手 (Settings → AI Assistant).
4. Back on the desktop, hold the trackpad or left mouse button on an empty spot. When the listening indicator appears, say "打开日历" (open Calendar) and let go.

After you close the main window, TapKite stays in the menu bar and gestures keep working.

## How to press

|  | Commands, dictation | AI |
|---|---|---|
| Trackpad | Press down and hold | Press down with two fingers and hold |
| Mouse | Hold the left button | Hold the right button |
| Apple Pencil (Sidecar) | Hold still | Tap once, then immediately hold |
| Finger (Sidecar, macOS 27 + iPadOS 27) | Hold still | Hold with two fingers, or tap once and immediately hold |
| Keyboard | — | Double-tap the left ⌘ to type |

- Holding for 0.5 seconds counts as a long press by default. You can change this in settings. If you move after pressing, it is still an ordinary drag.
- Hold to speak, release to finish. If you press and let go right away, it stops by itself when you finish speaking. Press Esc to cancel.
- Long press can be turned off separately for the trackpad, the mouse and Apple Pencil.

### Hold the desktop: system commands

| Example | What it does |
|---|---|
| 打开日历 / 启动音乐 / 打开日历和提醒事项 (open one or several apps) | Opens or switches to the app. Understands Chinese names and aliases, and corrects homophones |
| 关闭音乐 / 强制退出音乐 (quit, force quit) | Quits the app |
| 调度中心 / 应用窗口 / 显示桌面 / 启动台 | Mission Control, App Exposé, Show Desktop, Launchpad |
| 切换到左边的桌面 / 去桌面 2 (go to the left desktop, go to desktop 2) | Switches desktops (Spaces) |
| 音量调到 30 / 静音 / 深色模式 / 锁屏 / 截屏 | Volume, mute, dark mode, lock screen, screenshot |
| 搜索 今天天气 / 打开 github.com (search, open a site) | Opens in your browser |

### Hold a title bar: window control

The window you hold is the window you are talking to. It gets a blue frame.

> Left / right / top / bottom, the four corners, left and right thirds and two-thirds, maximize, center, restore, enter / exit full screen, minimize, close, quit, move to the other display, new window / tab, reload

For a full-screen window, move the pointer to the top of the screen to reveal the title bar, hold it, and say "退出全屏" (exit full screen).

### Hold a text field: dictation

When you click into a text field, a microphone button also appears next to it. Click it to start speaking. It stops by itself when you finish.

| You say | What happens |
|---|---|
| Ordinary content | Typed into the field |
| 清空 / 删掉刚才那句 / 撤销 / 换行 / 发送 / 全选 / 复制 / 粘贴 (clear, delete the last sentence, undo, new line, send, select all, copy, paste) | Done on the spot |
| ……然后发送 (… then send) | Typed, then Return |
| 把 A 改成 B / 把 X 删掉 (change A to B, delete X) | Replaced in place. If A is not found, it is typed as ordinary content |
| 输入 清空 (type "clear") | Put 输入 first when you want the command word itself typed |

It works in terminals too. There, "把 A 改成 B" changes only the line the cursor is on.

Dictation can use Apple's built-in speech recognition (Chinese), or be handed to a common third-party voice input app, system Dictation, or a shortcut you record. By default it follows your current input method.

### Touch gestures on a Sidecar iPad

| Gesture | What it does |
|---|---|
| Three-finger swipe up / down | Mission Control / App Exposé |
| Three-finger swipe left / right | Switch desktops. The direction can be reversed |
| Single-finger double tap on the text field you are typing in | Return |
| Long press, then drag without lifting | Drag files |

By default this works on all windows. TapKite then turns taps, swipes and pinches into clicks, scrolling and zooming, and Sidecar's own three-finger undo and pinch-to-copy are replaced.

## AI assistant

### In a text field: rewrite

Say "改得礼貌一点" (make it more polite) or "翻译成英文" (translate to English) and the text in the field is changed directly. "撤销" (undo) restores it. In an empty field, say "帮我写一段请假说明" (write me a leave request) and the draft is filled in. If what you say is a question, it goes to the agent together with the field's content.

### Everywhere else: hand it to the agent

The agent is a full Claude Code or Codex session. It knows where you pressed: on selected text it gets the selection, otherwise the passage under your finger and the text around it. The answer appears in a conversation card close to where you pressed:

- Expand any step to see which tool it used. Stop it at any time, or add something while it works.
- Ask follow-up questions, or edit something you said earlier and run it again. Text it wrote goes back into the original field with one click.
- Hold and speak somewhere else, and TapKite decides whether you are continuing or starting a new conversation. If it guesses wrong, one click fixes it.
- A card you have not touched for a minute moves to the top-right corner of the screen as a dot. Long-running work moves there sooner. When it finishes or needs a decision it expands again, without taking focus from what you are typing.

![You do your work, it does its own: while you write a weekly report, three jobs sit in the top-right corner, one done, one running, one waiting for your decision](docs/images/agent-parallel.webp)

Things that need your decision, or are worth keeping, become cards:

| Card | What it is for |
|---|---|
| Decision card | A few options to choose from. Click a button and the agent carries on |
| Result card | Findings, drafts, key points. Can hold images |
| View card | Tables, charts, timelines, or a small interface the agent draws, run in a sandbox with no network access |
| Permission card | Asks you before running a command or changing a file |

### When you would rather not speak: type

Double-tap the left ⌘ to open the AI input box, also called a note. If you set 设置 → AI 助手 → 唤起后 (Settings → AI Assistant → After the gesture) to 打字 (type), AI gestures open the note too.

- Return sends, ⇧Return adds a line, Esc cancels. A cancelled draft is kept for 10 minutes; press ↑ in the next note to get it back.
- What you pressed on comes along as a tag. Delete the tag if you don't want it. You can also point at something else on screen with 指一处 (Point, ⌘⇧P), capture a region with ⌘⇧S, or paste or drag in images and files.
- By default TapKite decides which conversation it goes to. Press Tab to choose yourself.

### Permission levels and backends

Choose how much the agent may do in 设置 → AI 助手 → 模型与操作权限 (Settings → AI Assistant → Models and permissions):

- **自动 (Auto)**: the AI service decides which actions to ask you about.
- **请求确认 (Ask first)**: asks before running commands or changing files. With Codex it is called 受限执行 (Restricted): Codex is limited to read-only, and actions such as writing files need your approval. Reading files, searching and opening web pages do not ask.
- **完全放行 (Allow everything)**: does things without asking.

The backend is chosen automatically by default: Claude Code first if it is signed in with a subscription, then Codex if it is signed in. If Antigravity (`agy`), Kimi Code (`kimi`), DeepSeek Harness (`dsh`) or Pi (`pi`) is installed, you can also pick it yourself. **DeepSeek Harness and Pi do not ask before acting.**

## Main window: reports, memory and automated tasks

- **事项与日报 (Matters and reports)**: a daily summary of what you and the AI did and what is unfinished, and a weekly report.
- **记忆 (Memory)**: preferences, corrections and project facts TapKite has noted. For each one you can see its source and change history, and delete it.
- **自动任务 (Automated tasks)**: tell the agent "每天早上九点看看仓库有没有新 issue" (check the repo for new issues at nine every morning), confirm, and it runs on time. A task can also run only when some condition is met.
- **记录 (Records)**: the history of voice entries and conversations. Closed conversations can be continued.

![It checks on schedule: told to look for new issues at nine every day, it shows a card at 09:00 with 2 new issues and buttons to fix one and draft a reply to the other](docs/images/agent-schedule.webp)

## Privacy

TapKite has no server of its own and no analytics.

- **Stays on this Mac**: the text of conversations and voice entries, memories, reports, tasks and logs. They are stored in `~/Library/Application Support/TapKite`, `~/tapkite` and `~/Library/Logs/TapKite`. Agent sessions are also kept in the records of Claude Code or Codex itself.
- **Sound**: an ordinary long press does not go through AI. Built-in recognition prefers to run on the device; when that is not supported, Apple recognizes the speech online. When dictation is handed to an input method, that input method's rules apply.
- **Goes to the AI service**: whenever you use AI, what you said, the text you pressed on and the text around it, the app and window name, the web address, and the index of memories go through Claude Code or Codex to its service. If you allowed Screen Recording, holding an image also sends a screenshot of that area. The same applies to files and web pages the agent reads itself.
- **Background tidy-up**: on by default. Once you complete the guide, it runs each day after 4 a.m. when the Mac is idle. It reads your TapKite conversations, tracked matters and memories, excerpts projects you recently worked on in Claude Code and Codex, and uses skills you have installed to look at work messages and documents and see who reached out to you. What it reads is handed to the AI service. Requests to send, edit or delete are blocked when they reach TapKite.
- **Update checks**: a copy installed from the release page asks GitHub once a day for updates. Turn off 自动更新 (Automatic updates) in 设置 → 通用 (Settings → General) to stop it.
- **How to turn it off**: on the first welcome screen, or in 设置 → 通用 → 整理设置 (Settings → General → Tidy-up settings), turn off 自动整理日报和记忆 (Tidy up daily reports and memory automatically). 其他项目的进展 (Progress on other projects) and 看谁找过你 (See who reached out to you) can be turned off separately. Pausing gestures does not turn off the tidy-up or automated tasks. Turning off 保存语音与对话记录 (Save voice and conversation history) stops saving new voice entries and conversations and also pauses the automatic tidy-up, but task run information is still saved.

TapKite can only review authorization requests that the AI client forwards to it, and it does not put third-party programs in a separate sandbox.

For every detail, see [Privacy and data](docs/privacy.en.md).

## FAQ

**Can I use it without an iPad?**
Yes. Trackpad and mouse long press are on by default, and everything except the Sidecar touch gestures works the same.

**Does the AI cost money?**
TapKite is free. The AI uses your own Claude Code or Codex account, and usage counts there. The background tidy-up and automated tasks use it too.

**The AI is too slow.**
In 设置 → AI 助手 → 模型与操作权限 (Settings → AI Assistant → Models and permissions), pick a faster model or lower reasoning effort for 回答问题 (Answering).

**Fingers do nothing on Sidecar with macOS 26.**
macOS 26 does not give apps the finger positions. Use Apple Pencil, the trackpad or the mouse, or upgrade to macOS 27.

## Learn more

- [User guide](docs/guide.md) (in Chinese): getting started, every page of the main window, cards, automatic tasks, FAQ
- [How it works](docs/how-it-works.md) (in Chinese): how Sidecar touches are captured, how the AI backend and cards work, known limitations
- [Privacy and data](docs/privacy.en.md): what is read, what is stored, who receives it, how to turn it off
- [Development guide](docs/development.md) (in Chinese): building, signing, code layout, tests and debugging

## License

Licensed under the Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for details.

Copyright (c) 2026 Xiaohongshu.
