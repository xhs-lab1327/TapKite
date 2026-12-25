"""Validate local AppKit events and encode only the observed window frames.

Run after Tests/PracticeTests/run.sh --recovery. Python 3, ffmpeg and ffprobe
are sufficient. No graphics or annotations are added to the recording.
"""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

root = Path(sys.argv[1] if len(sys.argv) > 1 else "build/native14/practice/recovery").resolve()


def read(name):
    return json.loads((root / name).read_text())


def run(*command):
    return subprocess.check_output(command, cwd=root, text=True)


def require(condition, explanation):
    if not condition:
        raise SystemExit("FAIL " + explanation)


window, events, frames = read("window.json"), read("events.json"), read("trace.json")
threshold = window["holdThreshold"]
require(len(frames) > 75 and threshold == 0.5, "missing frames or incorrect threshold")
require(all(a["t"] < b["t"] for a, b in zip(frames, frames[1:])), "non-monotonic frame times")
require(all(a["t"] <= b["t"] for a, b in zip(events, events[1:])), "event times reversed")
require(all(e["window"] == window["window"] and e["modelCalls"] == e["completed"] == 0
            for e in frames + events), "window changed, model called or exercise completed")
require(all(e["surfaceCount"] == e["speechStarts"] == 0 and not e["running"]
            for e in frames + events if e["phase"] in ("starting", "failed", "recheck")),
        "practice active while service blocked")


def select(action, phase=None):
    hits = [e for e in events if e["action"] == action and (phase is None or e["phase"] == phase)]
    require(len(hits) == 1, "expected one " + action + " in " + str(phase))
    return hits[0]


observed = [e for e in events if e.get("source") == "TestWindow.sendEvent"]
require(len(observed) == 18, "expected 18 local key and mouse events")
durations = {}
for state in ("starting", "failed"):
    inputs = [e for e in observed if e["phase"] == state and not e["action"].startswith("left")]
    require([(e["action"], e.get("keyCode")) for e in inputs] ==
            [("key.down", 49), ("key.up", 49), ("key.down", 36), ("key.up", 36),
             ("right.down", None), ("right.up", None)], state + " input pairs")
    durations[state] = [inputs[i+1]["t"] - inputs[i]["t"] for i in (0, 2, 4)]
    require(min(durations[state]) >= threshold, state + " hold shorter than threshold")
    require(all(e["availabilityChecks"] == e["settingsVisits"] == 0 for e in inputs),
            "unrequested retry")

down, up = select("left.down"), select("left.up")
fail = select("fixture.startFailed")["t"]
request = select("settings.callback")["t"]
retry = select("fixture.manualRetry")["t"]
available = select("fixture.available")["t"]
hold = select("right.down", "hold")
start = select("speech.start")["t"]
partial = select("fixture.partial")["t"]
esc = select("key.down", "listening")
end = select("verified.cancelled")
require(fail < down["t"] < up["t"] <= request < retry < select("fixture.started")["t"] < available,
        "settings callback or simulated retry out of order")
require(hold["t"] - available > threshold and start - hold["t"] > threshold - 0.01 and
        start < partial < esc["t"] < end["t"], "unexpected speech timing")
require(all(e["speechStarts"] == 0 and not e["running"] for e in events + frames if e["t"] < hold["t"]),
        "automatic speech start")
require(any(e["surfaceCount"] == 1 and not e["running"] for e in frames if e["phase"] == "ready"),
        "missing recovered, silent practice target")
require(all((e["x"], e["y"]) == (hold["x"], hold["y"]) for e in observed
            if e["action"].startswith("right")), "mouse target changed")
require(esc["keyCode"] == 53 and esc["running"] and esc["firstResponderIsSurface"] and
        not select("right.up", "listening")["running"], "Esc did not cancel before release")
require(not end["running"] and end["mockPartials"] == end["speechStarts"] ==
        end["settingsVisits"] == end["availabilityChecks"] == 1, "unexpected final state")

# Frame names must stay within the local capture directory. Millisecond packet
# duration is computed from adjacent observed times, so rounding cannot drift.
records = ["ffconcat version 1.0"]
ticks = [round(1000*(f["t"]-frames[0]["t"])) for f in frames]
for i, item in enumerate(frames):
    name = "frames/frame-%04d.png" % i
    require(item["file"] == name and (root / name).is_file(), "missing " + name)
    records.extend(["file '" + name + "'", "option framerate 1000"])
    if i + 1 < len(ticks):
        delta = ticks[i+1] - ticks[i]
        require(0 < delta < 250, "unexpected gap between frames")
        records.append("duration %.3f" % (delta / 1000))
(root / "frames.ffconcat").write_text("\n".join(records) + "\n")


def still(name, candidates):
    require(candidates, "missing frame for " + name)
    source = root / candidates[len(candidates)//2]["file"]
    shutil.copyfile(source, root / (name + ".png"))
    return hashlib.sha256(source.read_bytes()).hexdigest()


images = {}
for state, name in [("starting", "small-light-local-starting"), ("failed", "small-light-local-start-failed"),
                    ("ready", "ready"), ("listening", "listening"), ("cancelled", "cancelled")]:
    images[name] = still(name, [f for f in frames if f["phase"] == state])
images["retry-pressed"] = still("retry-pressed", [f for f in frames if down["t"] < f["t"] < up["t"]])
require(len(set(images.values())) == len(images), "no visible change in recorded key states")

run("ffmpeg", "-nostdin", "-v", "error", "-y", "-protocol_whitelist", "file", "-f", "concat",
    "-safe", "0", "-i", "frames.ffconcat", "-an", "-fps_mode", "vfr", "-enc_time_base:v", "1/1000",
    "-pix_fmt", "yuv420p", "-vcodec", "libx264", "-crf", "15", "-movflags", "+faststart", "recovery.mp4")
probe = json.loads(run("ffprobe", "-v", "error", "-show_entries",
                       "stream=width,height,codec_type:frame=best_effort_timestamp_time", "-of", "json", "recovery.mp4"))
require(probe["streams"] == [{"width": 880, "height": 600, "codec_type": "video"}], "unexpected streams")
pts = [float(f["best_effort_timestamp_time"]) for f in probe["frames"]]
require(len(pts) == len(frames) and all(a < b for a, b in zip(pts, pts[1:])), "dropped or reordered frame")
error = max(abs(p-f["t"]+frames[0]["t"])*1000 for p, f in zip(pts, frames))
require(error < 1.1, "video timestamp drift")
result = dict(frameCount=len(frames), inputCount=len(observed), holds=durations,
              maxPresentationErrorMs=error, presentationTimes=pts, stillSHA256=images,
              speechDelay=start-hold["t"], silentAfterRecovery=hold["t"]-available, final=end)
(root / "verified.json").write_text(json.dumps(result, indent=2))
summary = f"""# AI 改写练习的启动失败与恢复

[原生窗口录像](recovery.mp4)共 {len(pts)} 帧，880 × 600 点，约 {pts[-1]:.2f} 秒。逐帧画面只取自本进程屏幕外的练习窗口。系统指针和按键不会画入窗口，实际收到的 18 个输入事件见[时序记录](events.json)。

| 录像秒数 | 测试动作和可核对的结果 |
| --- | --- |
| 0.00 | 服务启动中。空格、回车、鼠标右键各按住一次，练习输入视图为 0，语音启动 0 次 |
| {fail:.2f} | 启动失败。重复这三次输入，结果相同。六次最短 {min(map(min, durations.values())):.2f} 秒，触发阈值 {threshold:.2f} 秒 |
| {down['t']:.2f} | [按下前往设置重试](retry-pressed.png)，{request:.2f} 秒收到唯一设置回调 |
| {retry:.2f} | 测试替身模拟用户在设置中发起重查。录像始终停留在练习页 |
| {available:.2f} | 本机可用性替身返回成功。[恢复输入视图](ready.png)后仍保持静音，等待主动按住 |
| {hold['t']:.2f} | 在同一坐标按住鼠标右键。{start:.2f} 秒语音替身首次启动，{partial:.2f} 秒返回[合成识别结果](listening.png) |
| {esc['t']:.2f} | [Esc 取消](cancelled.png)后再松手，语音停止、模型请求 0 次、完成项 0 个 |

服务状态、设置重查和语音回调均为本机测试替身。测试不打开真实设置页，不访问麦克风或网络，不发送系统级输入，不录制用户屏幕。[逐帧记录](trace.json)和[编码校验](verified.json)显示，原始帧和视频帧数一致，展示时间最大偏差 {error:.3f} 毫秒。
"""
(root / "recovery.md").write_text(summary)
print(f"PASS {len(frames)} frames, 18 window input events, 6 blocked holds, one explicit start, "
      f"Esc cancel, zero model calls, timestamp error {error:.3f} ms")
