#!/usr/bin/env python3
"""架构和行为护栏。本地和 CI 跑同一份，几秒钟，不用编译。

  scripts/guard.py                     查结构：功能归属、跨功能依赖、全局单例、文件大小
  scripts/guard.py --against <提交>    再查行为：和那个提交比，删改了已有测试、放宽了限制，做这件事的那个提交要在说明里单独写一行：
                                       「行为变更：原来怎样，现在怎样」，或者行为没变、只动测试写法时「测试调整：为什么」；只动 modules.json 的登记时「护栏调整：为什么」；
                                       界面基准（Tests/UIBaseline/Baseline）变了，改它的每个提交都要写「界面调整：改了什么」
  scripts/guard.py --tighten           依赖和大小变好以后，把 modules.json 里的旧例外收紧（只会收紧）
  scripts/guard.py --tests <提交>      打印改动涉及的功能对应哪几项测试（scripts/test.sh --changed 用）

规则写在 scripts/modules.json。依赖按顶层声明的名字认，不是编译器级别的分析。
"""
import collections, json, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONFIG = ROOT / "scripts/modules.json"
DECL = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*((?:\w+ )*)(?:class|struct|enum|protocol|actor|typealias|func|let|var)\s+(\w+)", re.M)
DECLARED = re.compile(r"^(行为变更|测试调整|护栏调整)[：:]\s*\S", re.M)
BASELINE, REDRAWN = "Tests/UIBaseline/Baseline/", re.compile(r"^界面调整[：:]\s*\S", re.M)
SYSTEM_SHARED = {"NSWorkspace", "NSApplication", "URLSession", "NSDocumentController", "NSFontManager", "NSColorPanel"}
# 功能里面的分层：每层能用哪几层
INNER = {"Domain": (), "Application": ("Domain",), "Infrastructure": ("Application", "Domain"), "Presentation": ("Application", "Domain")}
TRIVIAL = re.compile(r"^\s*(//.*|#.*|import \w+|[\]\[(){},]*)\s*$")   # 删了也不影响查什么的行


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), "-c", "core.quotepath=off", *args], check=True, capture_output=True, text=True).stdout


def code_only(text):
    """去掉注释和字符串里的字，留下字符串插值里的代码。逐段扫，注释里的引号、字符串里的 // 都不会认错。"""
    out, n = [], len(text)
    mark = re.compile(r'//|/\*|#+/|#*"')

    def string(i, hashes):
        """i 在开头的引号上，返回结束后的位置。"""
        long = text.startswith('"""', i)
        close, slash = ('"""' if long else '"') + "#" * hashes, "\\" + "#" * hashes
        i += 3 if long else 1
        while i < n:
            if text.startswith(slash, i):
                i += len(slash)
                if text.startswith("(", i):
                    out.append(" ")
                    i = code(i + 1, True)
                    out.append(" ")
                else:
                    i += 1
            elif text.startswith(close, i):
                return i + len(close)
            elif text[i] == "\n" and not long:
                return i
            else:
                i += 1
        return n

    def code(i, inner):
        """inner：在插值的括号里，扫到配对的右括号为止。"""
        depth = 0
        stop = re.compile(r'//|/\*|#+/|#*"|[()]') if inner else mark
        while i < n:
            m = stop.search(text, i)
            if not m:
                out.append(text[i:])
                return n
            out.append(text[i:m.start()])
            t, i = m.group(), m.end()
            if t == "//":
                i = text.find("\n", i)
                if i < 0:
                    return n
            elif t == "/*":
                level = 1
                while level:
                    e = re.compile(r"/\*|\*/").search(text, i)
                    if not e:
                        return n
                    level, i = level + (1 if e.group() == "/*" else -1), e.end()
            elif t[0] == "#" and t[-1] == "/":   # 正则字面量 #/…/#
                e = text.find("/" + t[:-1], i)
                i = n if e < 0 else e + len(t)
            elif t.endswith('"'):
                out.append('""')
                i = string(m.end() - 1, len(t) - 1)
            else:
                out.append(t)
                depth += 1 if t == "(" else -1
                if depth < 0:
                    out.pop()
                    return i
        return n

    code(0, False)
    return "".join(out)


def scan():
    paths = {}
    for p in sorted((ROOT / "Sources").rglob("*.swift")):
        if p.name in paths:
            sys.exit(f"✗ 两个源码文件重名：{paths[p.name].relative_to(ROOT)} 和 {p.relative_to(ROOT)}")
        paths[p.name] = p
    raw = {n: p.read_text(encoding="utf-8") for n, p in paths.items()}
    code = {n: code_only(t) for n, t in raw.items()}
    for name, text in code.items():   # 认错了注释或字符串，后面的代码会整段漏查，宁可报出来
        if text.count("{") != text.count("}"):
            sys.exit(f"✗ {name} 的大括号配不上，护栏没认对里面的注释、字符串或正则，先修 scripts/guard.py")
    owners, types = collections.defaultdict(set), set()   # 三个字以内的只认类型，变量名太容易撞
    for name, text in code.items():
        for m in DECL.finditer(text):
            if "private" not in m.group(1):
                owners[m.group(2)].add(name)
                if m.group(2)[0].isupper():
                    types.add(m.group(2))
    owner = {k: next(iter(v)) for k, v in owners.items() if len(v) == 1 and (len(k) > 3 or k in types)}
    edges = collections.defaultdict(set)
    for name, text in code.items():
        nested = set(re.findall(r"^\s+(?:\w+ )*(?:class|struct|enum|protocol|typealias) (\w+)", text, re.M))   # 文件里自己有同名的嵌套类型
        for token in set(re.findall(r"(?<![.\w])[A-Za-z_]\w+", text)) - nested:
            target = owner.get(token)
            if target and target != name:
                edges[(name, target)].add(token)
    return raw, code, edges, {n: p.relative_to(ROOT) for n, p in paths.items()}


def home_of(cfg):
    """文件 → 功能。App 和 Shared 也算一格。"""
    home, bad = {}, []
    for name, spec in cfg["features"].items():
        for f in spec["files"]:
            if f in home:
                bad.append(f"{f} 同时写在 {home[f]} 和 {name} 里")
            home[f] = name
    return home, bad


def loops(pairs):
    """落在环里的功能依赖。"""
    reach = collections.defaultdict(set)
    for a, b in pairs:
        reach[a].add(b)
    grew = True
    while grew:
        grew = False
        for a in list(reach):
            more = set().union(*(reach.get(b, set()) for b in reach[a])) - reach[a]
            if more:
                reach[a] |= more
                grew = True
    return {f"{a} -> {b}" for a, b in pairs if a in reach.get(b, set())}


def globals_used(code):
    """每个全局单例被调用几次；纯规则文件里取全局对象、当前时间、偏好设置几次。"""
    singles = collections.Counter()
    for text in code.values():
        singles.update(n for n in re.findall(r"\b([A-Z]\w*)\.shared\b", text) if n not in SYSTEM_SHARED)
        # 省略类型名的写法也算：var hud: HUDController { .shared }、history: History = .shared
        short = len(re.findall(r"(?<!storageMode = )(?<![\w)\]>?!])\.shared\b", text))
        named = re.findall(r":\s*([A-Z]\w*)[?!]?\s*[={]\s*(?:return\s+)?\.shared\b", text)
        singles.update(n for n in named if n not in SYSTEM_SHARED)
        if short > len(named):
            singles["（没写类型名）"] += short - len(named)
    return singles, lambda f: len(re.findall(r"\.shared\b|\bDate\(\)|\bDate\.now\b|\bUserDefaults\b", code[f]))


def structure(cfg, raw, code, edges, paths, tighten):
    home, bad = home_of(cfg)
    for f in sorted(raw.keys() - home.keys()):
        bad.append(f"新文件 {f} 还没归到功能：在 scripts/modules.json 里选一个")
    for f in sorted(home.keys() - raw.keys()):
        bad.append(f"modules.json 里的 {f} 已经不在了，删掉那一项")

    # 功能之间：旧依赖按「谁用谁的哪个类型」登记，拆文件不会冒出新的
    old = {k: set(v) for k, v in cfg["legacyCross"].items()}
    seen, pairs = collections.defaultdict(set), set()
    for (a, b), names in sorted(edges.items()):
        if a not in home or b not in home or home[a] == home[b] or home[a] == "App" or (home[b] == "Shared"):
            continue
        x, y = home[a], home[b]
        key = f"{x} -> {y}"
        pairs.add((x, y))
        if b == f"{y}API.swift" and x != "Shared":
            continue   # 公开接口，随便用，只是不能成环
        seen[key] |= names
        for n in sorted(names - old.get(key, set())):
            if y == "App":
                how = "由 App 在启动时传进来，不要反过来找它"
            elif x == "Shared":
                how = "Shared 不能依赖任何功能"
            else:
                how = f"要用别的功能，走它的公开接口 {y}API.swift"
            bad.append(f"{a}（{x}）直接用了 {y} 的 {n}：{how}")
    ring = loops({p for p in pairs if "App" not in p and "Shared" not in p})
    for key in sorted(ring - set(cfg["legacyCycles"])):
        bad.append(f"功能互相依赖成环：{key} 是新加的")

    # 功能里面：放进分层目录的，依赖只能朝向 Domain
    layer = {f: next((l for l in INNER if l in p.parts), None) for f, p in paths.items()}
    for (a, b), names in sorted(edges.items()):
        if home.get(a) == home.get(b) and layer[a] and layer[b] and layer[a] != layer[b] and layer[b] not in INNER[layer[a]]:
            bad.append(f"{a}（{layer[a]}）用了 {b}（{layer[b]}）的 {'、'.join(sorted(names)[:3])}：依赖要朝向 Domain")

    singles, impure = globals_used(code)
    for n, c in sorted(singles.items()):
        if c > cfg["singletons"].get(n, 0):
            bad.append(f"{n}.shared 用了 {c} 处，登记的是 {cfg['singletons'].get(n, 0)} 处：需要的东西从外面传进来")
    domain = {f for f in raw if f in cfg["domain"] or layer[f] == "Domain" or f.endswith("Reducer.swift")}
    for f in sorted(domain):
        if (m := re.search(r"^\s*(?:@\w+\s+)*import (?:\w+ )?(Cocoa|AppKit|SwiftUI|WebKit)\b", raw[f], re.M)) and f not in cfg["legacyImpure"]:
            bad.append(f"{f} 是纯规则，不能 import {m.group(1)}")
        if impure(f) > cfg["legacyImpure"].get(f, 0):
            bad.append(f"{f} 是纯规则，不能自己取全局对象、当前时间或偏好设置（{impure(f)} 处，登记的是 {cfg['legacyImpure'].get(f, 0)} 处）：当参数传进来")

    limit, caps, sizes = cfg["maxLines"], cfg["legacyLines"], {f: t.count("\n") for f, t in raw.items()}
    for f, n in sizes.items():
        if n > caps.get(f, limit):
            bad.append(f"{f} 有 {n} 行，上限 {caps.get(f, limit)}。新逻辑写进新文件，别再往里加")

    if tighten:
        cfg["legacyCross"] = {k: sorted(v & seen[k]) for k, v in sorted(old.items()) if v & seen[k]}
        cfg["legacyCycles"] = sorted(set(cfg["legacyCycles"]) & ring)
        cfg["singletons"] = {n: min(c, singles[n]) for n, c in sorted(cfg["singletons"].items()) if singles[n]}
        cfg["legacyImpure"] = {f: min(c, impure(f)) for f, c in sorted(cfg["legacyImpure"].items()) if f in raw}
        cfg["legacyLines"] = {f: min(c, sizes[f]) for f, c in sorted(caps.items()) if sizes.get(f, 0) > limit}
        CONFIG.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    else:
        gone = [f"{k}：{n}" for k, v in sorted(old.items()) for n in sorted(v - seen[k])] + sorted(set(cfg["legacyCycles"]) - ring)
        if gone:
            bad.append(f"有 {len(gone)} 条登记的旧依赖已经没了（{gone[0]}）：运行 scripts/guard.py --tighten 删掉，免得再长回来")
    return bad, sum(map(len, seen.values())), len(ring), sum(singles.values())


def loosened(old, new):
    """modules.json 放宽了哪些限制。"""
    if "features" not in old:   # 之前是另一种写法，没法比
        return set()
    out = {f"新增跨功能依赖 {k}：{n}" for k, v in new["legacyCross"].items() for n in set(v) - set(old["legacyCross"].get(k, []))}
    out |= {f"允许成环 {k}" for k in set(new["legacyCycles"]) - set(old["legacyCycles"])}
    for key, what in (("singletons", "{}.shared 的上限放宽到 {}"), ("legacyImpure", "纯规则文件 {} 的例外放宽到 {}")):
        out |= {what.format(k, c) for k, c in new[key].items() if c > old[key].get(k, -1 if key == "legacyImpure" else 0)}
    out |= {f"{f} 的行数上限放宽到 {c}" for f, c in new["legacyLines"].items() if c > old["legacyLines"].get(f, old["maxLines"])}
    if new["maxLines"] > old["maxLines"]:
        out.add(f"行数上限放宽到 {new['maxLines']}")
    out |= {f"{f} 不再要求是纯规则" for f in set(old["domain"]) - set(new["domain"]) if any(f in s["files"] for s in new["features"].values())}
    before, now = home_of(old)[0], home_of(new)[0]
    out |= {f"{f} 从 {before[f]} 换到 {now[f]}" for f in before.keys() & now.keys() if before[f] != now[f]}
    out |= {f"{now[f]} 里加了 {f}" for f in now.keys() - before.keys() if now[f] in ("App", "Shared")}
    return out


def counts(text):
    return {k: int(v) for k, v in (l.split() for l in text.splitlines() if l.strip() and not l.startswith("#"))}


def weakened(a, b):
    """从 a 到 b（None 是工作区），哪些保护变松了。返回 {(文件, 内容): 几处}。"""
    def read(rev, path):
        try:
            return (ROOT / path).read_text(encoding="utf-8") if rev is None else git("show", f"{rev}:{path}")
        except (subprocess.CalledProcessError, FileNotFoundError):
            return None
    out, file = collections.Counter(), ""
    for line in git("diff", "-M", "--unified=0", a, *([b] if b else []), "--", "Tests").splitlines():
        if line.startswith("--- "):
            file = line[6:] if line.startswith("--- a/") else ""
        elif line.startswith("+++ "):
            continue
        elif file and line[:1] in "+-" and not file.startswith(BASELINE) and not file.endswith(("counts.txt", ".md")) and not TRIVIAL.match(line[1:]):
            out[(file, line[1:].strip())] += 1 if line[0] == "-" else -1   # 同一个文件里原样挪位置的抵掉
    out = collections.Counter({k: n for k, n in out.items() if n > 0})
    old, new = read(a, "Tests/counts.txt"), read(b, "Tests/counts.txt")
    if old is not None:
        now = counts(new or "")
        out.update(("Tests/counts.txt", f"{k} 的检查数调低到 {now.get(k, 0)}") for k, v in counts(old).items() if now.get(k, 0) < v)
    old, new = read(a, "scripts/modules.json"), read(b, "scripts/modules.json")
    if old is not None:
        out.update(("scripts/modules.json", x) for x in loosened(json.loads(old), json.loads(new or old)))
    return out


def fork(base):
    """从哪个提交分出来的。"""
    try:
        return git("merge-base", base, "HEAD").strip()
    except subprocess.CalledProcessError:   # 新分支第一次推送、强推之后，原来那个提交找不到
        print("▸ 找不到要比的提交，改成和上一个提交比")
        return git("rev-parse", "HEAD^").strip()


def redrawn(base):
    """变了的界面基准，返回（没声明的，声明过的）。改过它的每个提交都要有「界面调整：」，别的声明不算。"""
    changed = lambda *revs: {f for f in git("diff", "--no-renames", "--name-only", *revs, "--", BASELINE).split("\n") if f}
    said, silent = set(), {f: "改了还没提交" for f in changed("HEAD")}
    for rev in git("rev-list", "--no-merges", f"{base}..HEAD").split():
        if REDRAWN.search(git("show", "-s", "--format=%B", rev)):
            said |= changed(f"{rev}^", rev)
        else:
            silent |= {f: f"提交 {rev[:7]} 没写" for f in changed(f"{rev}^", rev)}
    net = changed(base)
    return [f"{f}：{silent.get(f, '没有哪个提交写了')}" for f in sorted(net) if f in silent or f not in said], sorted(net & said - silent.keys())


def behaviour(base):
    """返回（没人声明的，声明过的）。谁改的谁声明：别的提交里写的不算数。"""
    net, declared = weakened(base, None), collections.Counter()
    for rev in git("rev-list", "--no-merges", f"{base}..HEAD").split():
        if DECLARED.search(git("show", "-s", "--format=%B", rev)):
            declared += weakened(f"{rev}^", rev)
    return net - declared, net & declared


def suites(base, cfg):
    base = git("merge-base", base, "HEAD").strip()
    changed = set(git("diff", "--name-only", base).split("\n")) | set(git("ls-files", "--others", "--exclude-standard").split("\n"))
    picked = set()
    for path in filter(None, changed):
        p = pathlib.PurePath(path)
        if path in ("scripts/test.sh", "scripts/toolchain.sh"):
            return {"ALL"}
        for name, spec in cfg["features"].items():
            if p.parts[0] == "Sources" and p.name in spec["files"]:
                if name == "Shared":
                    return {"ALL"}   # 谁都在用
                picked |= set(spec["tests"])
        if p.parts[0] == "Tests" and len(p.parts) > 2:
            picked |= {p.parts[1], p.parts[2]}
            picked |= {"DreamProtocol"} if p.parts[1] == "DreamTests" else set()
            picked |= {"LogPrivacy"} if p.parts[1] == "LogPrivacyTests" else set()
            picked |= {"PiBridge"} if p.parts[1] == "PiBridgeTests" else set()
        if path == "Resources/pi-acp-bridge.mjs":
            picked.add("PiBridge")
    return picked


def main():
    args = sys.argv[1:]
    cfg = json.loads(CONFIG.read_text(encoding="utf-8"))
    if args[:1] == ["--tests"]:
        print(*sorted(suites(args[1], cfg)))
        return 0
    raw, code, edges, paths = scan()
    bad, cross, ring, singles = structure(cfg, raw, code, edges, paths, "--tighten" in args)
    if args[:1] == ["--against"]:
        base = fork(args[1])
        missing, declared = behaviour(base)
        quiet, redone = redrawn(base)
        show = lambda c: [f"{f}：{what[:100]}" for f, what in sorted(c)[:12]] + ([f"……一共 {len(c)} 处"] if len(c) > 12 else [])
        if declared:
            print("▸ 声明过的改动，评审时重点看：", *show(declared), sep="\n    ")
        if missing:
            bad += show(missing) + ["以上删改了已有测试或放宽了限制，做这件事的提交没有声明。有意的：在那个提交的说明里单独写一行「行为变更：原来怎样，现在怎样」（行为没变就写「测试调整：为什么」或「护栏调整：为什么」）。不是有意的：改回去"]
        if redone:
            print(f"▸ 界面基准变了 {len(redone)} 份，评审时看 git diff {BASELINE} 是不是说明里写的那样")
        if quiet:
            bad += quiet[:12] + ([f"……一共 {len(quiet)} 份"] if len(quiet) > 12 else []) + ["以上界面基准变了，改它的提交没有声明。有意改界面：在那个提交的说明里单独写一行「界面调整：改了什么」。不是有意的：把界面改回去，别更新基准"]
    if bad:
        print(f"✗ 护栏没过（{len(bad)} 处）", *bad, sep="\n    ", file=sys.stderr)
        return 1
    print(f"✓ 护栏通过：{len(raw)} 个文件。还欠着：跨功能直接用 {cross} 处，成环的功能依赖 {ring} 条，全局单例 {singles} 处")
    return 0


if __name__ == "__main__":
    sys.exit(main())
