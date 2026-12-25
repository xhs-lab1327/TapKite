"""Compare a fresh five-pass AppKit recording at both sizes, keeping original failures.

The old 0.75 pt threshold treated the Web DOM as continuous but the PNGs as
integers. Retain it verbatim as a separate metric. Require <=80 ms for the
same pixel grid, 95%, 99% travel and the extra floating point check.
"""
import argparse
from pathlib import Path
from statistics import median
from math import floor
import json

from PIL import Image


def read(path):
    return json.loads(path.read_text())


def series(path):
    return [(f['t'], f['x']) for f in read(path)]


def observed(directory, width):
    data = []
    for f in read(directory / 'trace.json'):
        with Image.open(directory / f['file']) as img:
            if img.size != (width, 361 if width == 742 else 338):
                raise ValueError(f"wrong size {img.size}")
            rows = img.crop((0, 183, width, 203)).convert('RGB')
            pix = rows.load()
            # Same paper threshold and 1 px inset as measure.py.
            x = next(a for a in range(width) if any(min(pix[a, b]) > 242 for b in range(20))) - 1
        data.append((f['t'], x))
    if len(data) < 100 or data[0][0] > .1 or data[-1][0] < 4:
        raise ValueError("incomplete recording")
    if any(ta >= tb or tb - ta > .08 or xb > xa + 1 for (ta, xa), (tb, xb) in zip(data, data[1:])):
        raise ValueError("non-monotonic timestamps, missed frames or backwards travel")
    return data


def arrival(data):
    return next(t for t, x in data if abs(x - data[-1][1]) < .75)


def reached(data, percent):
    first, last = data[0][1], data[-1][1]
    return next(t for t, x in data if (first - x) / (first - last) >= percent / 100)


def compare(web, trace, width):
    # Origin of the reference gesture stage is x=159, width 742 CSS px.
    grid = [(t, floor((x - 159) * width / 742 + .5)) for t, x in web]
    if any(abs(trace[j][1] - grid[j][1]) > 1 for j in (0, -1)):
        raise ValueError("inconsistent start/end geometry")
    delta = lambda a,b: round(1000 * (a - b), 3)
    sample = {'count': len(trace), 'firstX': trace[0][1], 'lastX': trace[-1][1],
              'originalMs': delta(arrival(trace), arrival(web)),
              'integerMs': delta(arrival(trace), arrival(grid)),
              't95Ms': delta(reached(trace, 95), reached(web, 95)),
              't99Ms': delta(reached(trace, 99), reached(web, 99))}
    sample['tail'] = [[round(t, 6), x] for t, x in trace if 3.19 <= t < 3.8]
    return sample


def summarize(values):
    return {key: {'medianAbsoluteMs': round(median(abs(v[key]) for v in values), 3),
                  'maxAbsoluteMs': max(abs(v[key]) for v in values)}
            for key in ('originalMs', 'integerMs', 't95Ms', 't99Ms')}


def run():
    parser = argparse.ArgumentParser()
    parser.add_argument('folder', type=Path, help='the repeat/ folder from --motion-repeat')
    parser.add_argument('--prior', nargs=3, type=Path, metavar=('STD', 'SMALL_FIRST', 'SMALL_SECOND'),
                        help='include three earlier forward/ capture directories')
    parser.add_argument('--out', type=Path)
    args = parser.parse_args()
    web = series(Path(__file__).with_name('web-motion.json'))
    report = {'limitMs': 80, 'repeatCountPerSize': 5,
              'originalRule': 'First frame within 0.75 points of final left edge. Web DOM floats and native PNG integers.',
              'supplement': 'Web left edge projected to native width at 1x and rounded to the nearest pixel. t95 and t99 use native PNG travel fractions versus unrounded DOM. Float layout is sampled every 1ms separately.',
              'webArrivalMs': round(1000 * arrival(web), 3),
              'sizes': {}}
    for size, width in [('standard', 742), ('small', 695)]:
        prior = [] if not args.prior else args.prior[:1] if size == 'standard' else args.prior[1:]
        extra = [compare(web, observed(path, width), width) for path in prior]
        samples = [compare(web, observed(args.folder / f'{size}-{i}' / 'forward', width), width)
                   for i in range(1, 6)]
        layout = series(args.folder / (size + '.json'))
        float_ms = {f't{pct}Ms':round(1000 * (reached(layout, pct) - reached(web, pct)),3)
                    for pct in [95, 99]}
        summary = summarize(samples)
        combined = summarize(extra + samples)
        flags = [i+1 for i, item in enumerate(extra + samples) if abs(item['originalMs']) > 80]
        print(size, json.dumps(summary), 'float',float_ms, 'original rule exceptions', flags)
        report['sizes'][size] = {'width':width, 'fiveRuns':summary, 'allRuns':combined, 'float':float_ms,
                                 'originalOverLimitInCaptureOrder':flags,'prior':extra,'repeat':samples}
        if max([v['maxAbsoluteMs'] for k,v in combined.items() if k != 'originalMs'] +
               [abs(v) for v in float_ms.values()]) > 80:
            raise ValueError("supplementary timing exceeds 80ms")
    (args.out or args.folder/'comparison.json').write_text(json.dumps(report,indent=2)+'\n')


if __name__ == '__main__':
    run()
