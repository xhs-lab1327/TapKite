# 部署前检查官网：英文页是不是由现在的中文页生成的、引用的本地文件和页内锚点在不在。
#   python3 scripts/site-check.py
import os, re, subprocess, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
SITE = os.path.join(ROOT, 'site')
bad = []


def read(name):
    with open(os.path.join(SITE, name), encoding='utf-8') as f:
        return f.read()


before = read('en.html')
r = subprocess.run([sys.executable, os.path.join(ROOT, 'scripts', 'site-en.py')], capture_output=True, text=True)
if r.returncode:
    bad.append('生成英文页出错：' + (r.stderr.strip().splitlines() or ['没有说明'])[-1])
elif read('en.html') != before:
    bad.append('en.html 不是最新的：运行 python3 scripts/site-en.py，再提交')
    with open(os.path.join(SITE, 'en.html'), 'w', encoding='utf-8') as f:
        f.write(before)

for page in ('index.html', 'en.html'):
    s = read(page)
    ids = set(re.findall(r'\bid="([^"]+)"', s))
    for u in re.findall(r'\b(?:src|href)="([^"]+)"', s):
        if u.startswith('#'):
            if u[1:] not in ids: bad.append(f'{page}：没有 {u} 这个位置')
        elif u.startswith('/'):
            bad.append(f'{page}：{u} 是绝对路径，部署在子目录下会打不开')
        elif not re.match(r'[a-z]+:', u) and not os.path.isfile(os.path.join(SITE, u.split('#')[0].split('?')[0])):
            bad.append(f'{page}：找不到 {u}')
for u in re.findall(r'url\(([^)]+)\)', read('style.css')):
    u = u.strip('"\'')
    if not u.startswith(('data:', '#')) and not os.path.isfile(os.path.join(SITE, u)): bad.append(f'style.css：找不到 {u}')

print('\n'.join('✗ ' + b for b in bad) if bad else '✓ 官网检查通过')
sys.exit(bool(bad))
