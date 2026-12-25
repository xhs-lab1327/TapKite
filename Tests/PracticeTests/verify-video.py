"""Check the actual presentation timestamps after H.264 encoding."""
from pathlib import Path
import json, subprocess, sys
root = Path(sys.argv[1] if len(sys.argv)>1 else 'build/native14/practice').resolve()
result = {}
for mode in ('forward','reduced','interrupt','compact'):
    folder=root/'motion'/mode
    video=folder/(mode+'.mp4')
    records=json.loads((folder/'trace.json').read_text())
    data=json.loads(subprocess.check_output(['ffprobe','-loglevel','error','-select_streams','v:0','-show_entries',
        'frame=best_effort_timestamp_time','-of','json',str(video)],text=True))
    pts=[float(frame['best_effort_timestamp_time']) for frame in data['frames']]
    captures=[f['t']-records[0]['t'] for f in records]
    assert len(captures)==len(pts)>0,(mode,len(captures),len(pts))
    assert all(a<b for a,b in zip(pts,pts[1:])),mode
    delta=[abs(a-b)*1000 for a,b in zip(pts,captures)]
    assert max(delta)<1.1,(mode,max(delta))
    result[mode]=dict(captured=len(captures),encoded=len(pts),firstPTS=pts[0],lastPTS=pts[-1],
        lastCaptureRelative=captures[-1],maxDeltaMs=max(delta))
    print(f"PASS {mode} · {len(pts)} frames · first {pts[0]:.3f} s · last {pts[-1]:.3f} s · max error {max(delta):.3f} ms")
(root/'motion'/'pts.json').write_text(json.dumps(result,indent=2))
