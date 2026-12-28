# Privacy and data

[简体中文](privacy.md) | **English**

This page lists what TapKite reads, what it stores, who receives it, and how to turn each part off. For the short version, read [Privacy in the README](../README.en.md#privacy).

The app's interface is in Chinese, so setting names appear here in Chinese with an English gloss.

TapKite has no server of its own, and the code contains no analytics. Data leaves this Mac in these cases:

- When you use an AI feature, the content goes through the local client you chose (Claude Code, Codex and so on) to its service. The background tidy-up and automated tasks use the same path.
- When speech cannot be recognized on the device, the audio goes to Apple for online recognition. When dictation is handed to an input method, that input method's own rules apply.
- When you click 准备本机服务 (Prepare Local Service), adapters are downloaded from npm.
- A copy installed from the release page asks GitHub once a day whether there is an update, and downloads it if there is one. The request carries the app name and version, and GitHub sees your IP address. We only see the download counts GitHub publishes, and use them to estimate how many people use TapKite. Turn off 自动更新 (Automatic updates) in 设置 → 通用 (Settings → General) to stop this. A copy you build from source never checks.
- When you click an online image in a card, it is downloaded from the site that hosts it. For cards with a map, macOS fetches the map from Apple.
- When you ask it to search or open a web page, your browser opens it.
- Before a tidy-up starts, TapKite resolves the AI service's domain name once to check the network.

## Permissions

| Permission | Used for | When it is needed |
|---|---|---|
| Accessibility | Recognizing windows and text fields, moving windows, typing text | Required to control other apps |
| Microphone, Speech Recognition | Hearing you and turning speech into text | Required to speak. Not needed if you only type |
| Screen Recording | Letting AI see the image you press on or the window you are looking at | Optional |
| Desktop, Documents and Downloads | Letting AI read and organize files in these folders | Optional |
| Controlling other apps | Letting AI read web pages, fill in forms, draft emails | Optional, granted per app |

The agent is a child process of TapKite. macOS attributes its screenshots, file reads and control of other apps to TapKite, so these permissions are granted to TapKite.

When a permission has to be turned on in System Settings, TapKite opens the right pane and docks a short guide at the bottom of that window.

## Sound

- Commands, window control and dictation from an ordinary long press do not go through AI.
- Built-in recognition prefers to run on the device by default. If the system does not support that, or you turn off 优先使用设备端识别 (Prefer on-device recognition), Apple recognizes the speech online. Recognition is given a list of hint words, which includes the names of apps on this Mac and common commands.
- With built-in recognition, TapKite opens the microphone about 0.15 seconds into a press, before the long-press time is reached, so the first words are not lost. A slow click can therefore light the microphone indicator in the menu bar briefly. Only the last second of this sound is kept, in memory. If the press becomes a long press, up to half a second from before the start is sent to recognition with the rest. If not, the microphone closes at once and the sound is discarded. The microphone is not opened early when the input device is a Bluetooth headset.
- When dictation is handed to an input method, that input method does the recording and recognition. TapKite does not open the microphone early. Once dictation starts, and if it already has microphone permission, it opens a separate stream that only measures volume, to draw the waveform. That stream is not recorded, recognized or saved.

## What is sent when you use AI

AI requests go to the local client you selected, which connects to its service. Whether the service keeps them, and for how long, depends on the settings of that service and client.

- **The AI gesture in a text field**: what you said, the content of the field, the app name and window title, and the selected text (up to 600 characters). If you had other conversations in the last few minutes, their topic, last question, and originating app and window are included, to judge whether you are continuing one of them.
- **Handing something to the agent**: what you said, plus the context of the place you pressed:
  - the app, window title, web address and links;
  - the selected text (up to 3,000 characters) or the passage under your finger, plus about 800 characters before and after;
  - in a terminal, at most the last 60 lines on screen;
  - on an image or an area without text, if Screen Recording is allowed, a screenshot of that area;
  - screenshots, images and files you add yourself.
- **Every new agent session** also receives TapKite's instructions, the notes you wrote for the AI, and the index of confirmed memories (`memory/MEMORY.md`, up to 8,000 characters).
- Files, web pages and command output that the agent reads while working also become part of its session with the service.
- Practice in the first-run guide: rewriting and to-do extraction wait for a final speech recognition result, then send the instruction and the practice text to the selected AI. TapKite does not save practice records.

Until the AI service is ready, AI gestures do not open the microphone or read your selection.

## What is stored on this Mac

| Location | Content |
|---|---|
| `~/Library/Application Support/TapKite/History` | Voice entries and conversations. At most 300 ordinary conversations, 400 report conversations and 3,000 voice entries; the oldest are removed beyond that. Starred conversations are not removed |
| `~/tapkite/memory` | Memories, candidate memories and evidence, in a local git repository |
| `~/tapkite/matters`, `daily`, `weekly` | Tracked matters, daily reports, weekly reports |
| `~/tapkite/tasks` | Definitions, check scripts and run records of automated tasks |
| `~/tapkite/skills` | Skills you adopted and drafts you have not |
| `~/tapkite/work` | Files the agent generated for you to keep |
| `~/Library/Logs/TapKite` | Application and diagnostic logs, which may contain recognized text |
| `/tmp/tapkite` | Temporary files such as screenshots, cleaned up by the system |

If `~/tapkite` is already a source checkout, or already contains someone else's `AGENTS.md`, the working folder becomes `~/Library/Application Support/TapKite/Workspace`. See the [development guide](development.md) (in Chinese).

These are ordinary files. TapKite does not add encryption of its own.

AI clients keep sessions too. While 保存语音与对话记录 (Save voice and conversation history) is on, agent sessions are saved in the client's own session list, for example `~/.claude/projects` for Claude Code, so that a closed conversation can be continued. When you delete a conversation in TapKite, or it is removed because of the 300 limit, TapKite asks the client to delete its session too. If the client does not support deletion, the session stays there.

### Turning off 保存语音与对话记录 (Save voice and conversation history)

The switch is in 设置 → 通用 (Settings → General). It is on by default. Individual entries can be deleted in 记录 (Records).

- When it is off, new voice entries and conversations are not saved. Continuing an existing conversation still updates its original record.
- Application logs, diagnostic logs and terminal echoes also stop. Old files are not deleted. The setting is checked at the moment a log entry is submitted, so a recognition or AI result that arrives after you turn it back on may be logged.
- The automatic tidy-up pauses. A manual tidy-up still leaves the daily report file and the evidence for memory changes, which may contain summaries or local paths.
- Task run information and condition checks are saved separately and are not affected by this switch. They may contain summaries and local paths.
- System crash reports, web consoles and third-party services have their own rules, which this switch does not control.

## Background tidy-up (daily reports and memory)

The background tidy-up is on by default. It runs on schedule only when all three are true: the first-run guide is complete, the automatic tidy-up is on, and history saving is on. The default time is after 4 a.m. each day, and you can change it.

### How to turn it off

- On the first welcome screen, turn off 自动整理日报和记忆 (Tidy up daily reports and memory automatically), or click 调整范围 (Adjust scope) to choose session sources and projects.
- Later, open 整理设置 (Tidy-up settings) from 事项与日报 (Matters and reports), 记忆 (Memory) or 设置 → 通用 (Settings → General) to turn it off, change the time or change the scope. You can also turn off only 看谁找过你 (See who reached out to you).
- 其他项目的进展 (Progress on other projects) can be turned off separately in 设置 → 通用 (Settings → General).
- Turning off history saving also pauses the automatic tidy-up. The scheduled time can still be edited.
- Pausing global gestures does **not** turn off the tidy-up or automated tasks. Automated tasks have their own switches and trigger rules.

Turning off the automatic tidy-up requests that the automatic run in progress stop. When you narrow the projects or sources, both manual and automatic runs that are affected are asked to stop, and that run's report is not published. Content already handed to the service cannot be recalled, and local changes already made are not rolled back automatically.

### When it runs

- After the scheduled time, once the Mac has been idle for 10 minutes and no conversation or task is running.
- If the time was missed that day, TapKite may make it up once, at least 90 seconds after it starts or the Mac wakes. The Mac must be unlocked with no conversation or task running, but it does not have to be idle.
- You can also click 现在整理 (Tidy up now). A manual run uses existing records, matters and the selected projects.
- With history saving off, a manual run does not create a TapKite conversation for that run. If you turn saving off and on again during a run, saving resumes with the next run.

### What it reads and sends

The tidy-up is done by an AI session. Everything it reads is handed to the AI service used for the tidy-up:

- TapKite conversations since the last tidy-up, tracked matters, unfinished work, existing memories, and existing automated tasks.
- **Where tracked matters stand now**: the AI uses the skills you have installed to look at work messages and documents, read-only.
- **看谁找过你 (See who reached out to you)**: it checks who mentioned you and who is waiting for your reply in private chats since the last check, and lists them in the daily report under 找过你的 (Who reached out). On by default. If you have no skill that can read messages, the report has no such section.
- **Progress on other projects**: see the [next section](#progress-on-other-projects).

During this run the AI may also look at other files on this Mac and open web pages, read-only, and is not limited to the folders above. These requests are blocked when they reach TapKite:

- Commands that send, create, edit or delete. Blocked ones are noted in the daily report.
- Writing files outside memory, matters, reports, skill drafts and the run's own temporary folder.
- Reading the session folders of Claude Code and Codex directly, or the folders of projects you did not select.

### Progress on other projects

On by default. It adds the other projects you work on in Claude Code and Codex to the daily and weekly reports.

- **What is selected by default**: the first time you view the scope or complete the guide, TapKite records a cutoff time and selects projects from the 14 days before it whose session time and ownership can be verified. If the automatic tidy-up is paused at that point, only the time is recorded. Projects are looked up when you view the scope, run a manual tidy-up or resume the automatic one. Projects that appear later are not added automatically; you select them yourself.
- **Local check first**: TapKite looks for projects on this Mac and checks whether new projects have activity. Run details list at most four new, unselected projects by name, and are written to the daily report file.
- **What goes to the AI**: only sessions whose source and project are both selected are excerpted. An excerpt holds your messages and the last text reply of each turn, including text from before an interruption, up to about 300 and 500 characters each, going back at most 3 days. It also carries the project name, time, source, branch and so on, and may contain local paths of projects and worktrees. Tool call arguments and output are not included.
- **It also checks**: the AI may look at commits, merge requests and releases of the selected projects, read-only.
- **What is skipped**: a session that spans several projects, whose ownership cannot be verified, or that exceeds the safe reading limits is skipped entirely. Subfolders and worktrees that can be verified as the same repository count as the original project. The number skipped appears in the report's project section and in the run details under 原文 (Original). Skipped session paths are not listed.
- **After you turn it off**: TapKite stops excerpting sessions and checking projects for this section. Existing reports stay, and later weekly reports may quote older daily reports. Sources named by a tracked matter are checked separately and are not affected by this switch.

Every change takes effect immediately.

### Which AI service is used

Normally the one you selected in settings. If it does not support running in the background, or fails to finish the tidy-up that day, TapKite uses Claude Code or Codex if one is signed in on this Mac. The end of the daily report states which service did the run.

## Automated tasks

- **Creating**: TapKite first checks that the service and its tools are available, waiting up to 90 seconds in total. An unsent draft is kept only until you quit TapKite. You can keep writing after switching services or cancelling the check. Pi and DeepSeek Harness cannot create tasks here.
- **Confirming**: a task proposed by the AI is created only after you confirm it on the task card. The card says only what it does and when it runs (or how often it checks). If actions are allowed, or results do not go to the default conversation, there is one more line for each.
- **The check script of a conditional task** is written by the AI and is not shown on the card. When you confirm, TapKite runs it once on this Mac as a test without asking again, and creates the task if it passes. The script can read and write files and access the network. You can cancel during the test, but actions already performed cannot be undone. After that the script runs locally on schedule, even if the AI step is stopped because permissions could not be verified. It is not covered by the read-only limit. If it keeps failing, the AI may repair it automatically and keep using it, and TapKite tells you in the top-right corner afterwards.
- **只读 (Read-only) and 已授权 (Authorized)**:
  - In a read-only task, TapKite approves only a small set of query commands and writes to the task's own working folder.
  - In an authorized task, TapKite approves every one-time request the client forwards. Only the wording of the task limits what it may do.
- **Tasks that report back to the original conversation**: a task can send its result to the conversation that created it. That round uses the conversation's usual permission, which is the foreground level you chose in settings, including 完全放行 (Allow everything). The background limits below do not apply.

## What TapKite can and cannot control

- The foreground agent follows the level you chose: 自动 (Auto), 请求确认 (Ask first; called 受限执行, Restricted, with Codex) or 完全放行 (Allow everything). Requests to read files, search and open web pages are approved automatically at every level. DeepSeek Harness and Pi do not ask before acting.
- Automated tasks that run in their own background session, AI filtering of condition hits, and the background tidy-up do not inherit the foreground "Allow everything". In the background, Codex must confirm read-only mode, and Claude Code, Antigravity or Kimi Code must confirm default mode. If that cannot be confirmed, the run stops. Pi and DeepSeek Harness cannot do this background work.
- TapKite can only review authorization requests that the client forwards. Actions the client allows on its own are not brought to TapKite first, so TapKite cannot block them. Commands you have already allowed in Claude Code are one example.
- The local tool service for the agent listens only on `127.0.0.1` and requires a token.
- Third-party programs are not placed in a separate system sandbox. They can reach whatever your user account and the granted system permissions can reach.
