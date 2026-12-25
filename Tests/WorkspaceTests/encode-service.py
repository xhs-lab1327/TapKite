#!/usr/bin/env python3
"""Encode the isolated window frames from service-trace using their observed timestamps."""
import argparse
import concurrent.futures
import json
from pathlib import Path
import re
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("directory", type=Path, help="Folder containing events.json and trace/")
root = parser.parse_args().directory.resolve()
data = json.loads((root / "events.json").read_text())
frames = data["frames"]
assert len(frames) > 30 and all(re.fullmatch(r"frame-\d+\.png", frame["file"]) for frame in frames)
times = [frame["t"] - frames[0]["t"] for frame in frames]
assert all(b > a for a, b in zip(times, times[1:]))
events = data["events"]
assert len(events) == 11 and events[-1]["ready"] and events[-1]["starts"] == 2
assert not any(event["ready"] for event in events[6:-1])
profile = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"
target = root / "service.mp4"
with tempfile.TemporaryDirectory(prefix="tapkite-service-") as t:
    temp = Path(t)
    def prepare(frame):
        file = frame["file"]
        subprocess.run(["sips", "--matchTo", profile, "--resampleWidth", str(data["window"][0]),
                        str(root / "trace" / file), "--out", str(temp / file)], check=True,
                       stdout=subprocess.DEVNULL)
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        list(pool.map(prepare, frames))
    (root / "service.png").write_bytes((temp / frames[0]["file"]).read_bytes())
    lines = ["ffconcat version 1.0"]
    for i, frame in enumerate(frames):
        lines += ["file " + frame["file"], "option framerate 1000"]
        if i + 1 < len(times):
            lines.append("duration %.6f" % (times[i+1] - times[i]))
    (temp / "input.ffconcat").write_text("\n".join(lines) + "\n")
    subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-y", "-f", "concat", "-safe", "0",
                    "-i", "input.ffconcat", "-an", "-fps_mode", "vfr", "-enc_time_base", "1/1000",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "15", "-movflags", "+faststart",
                    str(target)], check=True, cwd=temp)

decoded = json.loads(subprocess.check_output([
    "ffprobe", "-v", "error", "-select_streams", "v", "-show_entries",
    "frame=best_effort_timestamp_time:format=duration", "-of", "json", str(target)
]))
pts = [float(frame["best_effort_timestamp_time"]) for frame in decoded["frames"]]
assert len(pts) == len(times)
max_error = max(abs(a - b) for a, b in zip(pts, times))
assert max_error < 0.0011
report = {
    "file": target.name, "count": len(pts), "seconds": float(decoded["format"]["duration"]),
    "maxErrorMs": round(max_error * 1000, 4), "framePts": pts, "sourceClock": "systemUptime",
    "sourceStart": frames[0]["t"]
}
(root / "service-pts.json").write_text(json.dumps(report, indent=2) + "\n")
print({k: v for k, v in report.items() if k != "framePts"})
