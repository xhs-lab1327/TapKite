"""QA for 1x offscreen AppKit captures. Uses visible geometry, never model poses."""
from pathlib import Path
from itertools import groupby
from PIL import Image
import numpy as np
import argparse, json, sys

parser = argparse.ArgumentParser()
parser.add_argument('folder', type=Path, nargs='?', default=Path('build/native14/practice'))
parser.add_argument('--small', action='store_true', help='use the 338pt-high exercise stage')
args = parser.parse_args()
root = args.folder.resolve()
small = args.small
motion = root / ('motion-small' if small else 'motion')
lesson = (338,695,3) if small else (361,742,3)
read = lambda p: json.loads(p.read_text())
write = lambda p,v: p.write_text(json.dumps(v,indent=2,ensure_ascii=False,default=lambda obj:obj.item()))
rgb = lambda p: np.asarray(Image.open(p).convert('RGB')).astype(np.int16)
checks=[]
def verify(title,passed):
    checks.append((title,bool(passed)))
    print(('PASS ' if passed else 'FAIL ')+title)

def analyze(mode):
    path = motion/mode
    frames = read(path/'trace.json')
    events = read(path/'events.json')
    compact = mode=='compact'
    concat=['ffconcat version 1.0']
    for i,f in enumerate(frames):
        img = rgb(path/f['file'])
        assert img.shape==((233,357,3) if compact else lesson)
        # Long horizontal scan through paper, plus a 1px inset for the edge.
        # In compact mode a glowing outline and caption may cover a single row.
        rows=img[109:165] if compact else img[183:203]
        white=np.where((rows>242).all(axis=2).any(axis=0))[0]
        f['x']=int(white[0])-1; f['width']=int(white[-1]-white[0]+3)
        if compact:
            # While the simulated window glows, locate the actual blue stroke
            # rather than the inboard pure-white region under that glow.
            edges=np.where(((rows[:,:,0]<80)&(rows[:,:,1]>90)&(rows[:,:,2]>240)).sum(axis=0)>8)[0]
            if len(edges)>1:
                f['x']=int(edges[0])+1; f['width']=int(edges[-1]-edges[0]-1)
        f['variance']=float(img[12:-12,12:-12,:].std())
        if not compact:
            # Press turns the bar amber. Speaking adds orange audio bars and a
            # wider message. Release removes the audio, keeping the small tip.
            tip=int((img[133:164,300:540,0]<80).any(axis=0).sum())
            wave=bool(((img[133:164,350:424,0]>230)&(img[133:164,350:424,2]<135)).any())
            f['tip']=tip
            f['wave']=wave
            f['holding']=img[88 if small else 92,246,2]<216
            # The displayed pointer has a dark solid fill unlike the pale card.
            # Exclude the dark pencil at x=553 in the upper right corner.
            left,top,right=(402,88,535) if small else (425,93,551)
            mask=(img[top:278,left:right,:]<46).all(axis=2)
            if small:
                mask[:22,98:]=False  # The pencil overlaps the search area only in the compact title bar.
            y,x=np.where(mask)
            f['cursor']=None if len(x)<40 else [int(x.min()+left),int(y.min()+top)]
        concat.append("file '"+f['file']+"'")
        concat.append("option framerate 1000")
        if i+1<len(frames): concat.append(f"duration {frames[i+1]['t']-f['t']:.6f}")
    (path/'frames.ffconcat').write_text('\n'.join(concat)+'\n')
    write(path/'geometry.json',frames)
    xs=np.array([f['x'] for f in frames])
    ws=np.array([f['width'] for f in frames])
    times=np.array([f['t'] for f in frames])
    stats=dict(count=len(frames),duration=times[-1],largestCaptureGapMs=1000*np.diff(times).max(),
               startX=xs[0],endX=xs[-1],startW=ws[0],endW=ws[-1],distinctPositions=len(set(xs)))
    verify(mode+' covers start, transition and end',times[0]<.1 and times[-1]>4)
    verify(mode+' no blank frame',all(f['variance']>14 for f in frames))
    if compact:
        verify(mode+' starting card',abs(xs[0]-73)<=2 and abs(ws[0]-211)<=2)
        verify(mode+' final card',abs(xs[-1]-9)<=2 and abs(ws[-1]-166)<=2)
        verify(mode+' no early movement',abs(xs[times<3.7]-73).max()<=2)
        verify(mode+' no escaped card',xs.min()>=0 and max(xs+ws)<357)
    else:
        x0,w0,x1,w1,bound=(142,410,10,332,555) if small else (152,438,11,354,592)
        verify(mode+' starting card',abs(xs[0]-x0)<=2 and abs(ws[0]-w0)<=2)
        verify(mode+' final card',abs(xs[-1]-x1)<=2 and abs(ws[-1]-w1)<=2)
        verify(mode+' card bounds and no double images',xs.min()>=x1-1 and xs.max()<=x0+(2 if small else 1) and max(xs+ws)<=bound and ws.min()>=w1-2 and ws.max()<=w0+2)
        verify(mode+' no early movement',abs(xs[times<3.19+events['replay']]-x0).max()<=2)
        verify(mode+' no horizontal bounce',np.diff(xs).max()<=1)
        if mode=='interrupt':
            quiet=[f for f in frames if events['interrupted']+.05 < f['t'] < events['replay']]
            verify('interrupted demo lost message, ring and pointer',len(quiet)>=6 and not any(f['tip'] or f['wave'] or f['cursor'] for f in quiet))
            verify('replay returned to pointer and tooltip',any(f['cursor'] and f['t']>events['replay'] for f in frames)
                   and any(f['wave'] and f['t']>events['replay'] for f in frames))
        elif mode=='reduced':
            verify('reduced no interpolated movement',len(set(xs))==2)
            still=[tuple(f['cursor']) for f in frames if f['cursor'] is not None and f['t']<1.1]
            verify('reduced fixed cursor',len(set(still))==1 and len(still)>6)
            verify('reduced passes through press, speak and release',any(f['wave'] for f in frames) and any(f['tip']>50 and f['t']>2.55 for f in frames))
        else:
            ref=root/'source'/'trace.json'
            source=read(ref if ref.is_file() else Path(__file__).with_name('web-motion.json'))
            sources={k:next(v)['t'] for k,v in groupby(source,key=lambda f:f['phase'])}
            starts={
                'press':next(f['t'] for f in frames if f['holding'] and f['tip']>50),
                'speak':next(f['t'] for f in frames if f['wave'] and f['tip']>90),
                'release':next(f['t'] for f in frames if f['t']>2 and f['holding'] and not f['wave'] and 50<f['tip']<90),
                'done':next(f['t'] for f in frames if f['t']>2.7 and not f['holding'] and f['tip']==0)
            }
            stats['stageMs']={key:{'web':sources[key]*1000,'native':n*1000,'delta':(n-sources[key])*1000} for key,n in starts.items()}
            verify('phase start errors <= 80ms',max(abs(s['delta']) for s in stats['stageMs'].values())<=80)
            cursor=[f['cursor'] for f in frames if .15<f['t']<1.1 and f['cursor']]
            verify('cursor moved to the correct point',len(cursor)>20 and abs(cursor[0][0]-cursor[-1][0]-107)<=2 and abs(cursor[0][1]-cursor[-1][1]-147)<=2)
            xweb=np.array([f['x']-159 for f in source])
            tweb=np.array([f['t'] for f in source])
            web=(xweb[0]-xweb)/(xweb[0]-xweb[-1])
            native=(xs[0]-xs)/(xs[0]-xs[-1])
            samples=np.linspace(3.19,3.77,100)
            err=abs(np.interp(samples,times,native)-np.interp(samples,tweb,web))
            stats['normalizedPositionMAE']=err.mean()
            stats['normalizedPositionMaxError']=err.max()
            stats['completedAt']=float(times[np.where(abs(xs-xs[-1])<.75)[0][0]])
            verify('position trajectory MAE <= .08',err.mean()<=.08)
            verify('arrival within 80ms in both renderers',abs(stats['completedAt']-tweb[np.where(abs(xweb-xweb[-1])<.75)[0][0]])<=.08)
    return stats

results={mode:analyze(mode) for mode in ('forward','reduced','interrupt','compact')}
write(motion/'measurements.json',dict(results=results,checks=checks))
if not all(p for _,p in checks): sys.exit(1)
