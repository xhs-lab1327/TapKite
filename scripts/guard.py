#!/usr/bin/env python3
"""架构和行为护栏。本地和 CI 跑同一份，几秒钟，不用编译。

  scripts/guard.py                     查结构：模块归属、依赖方向、文件大小
  scripts/guard.py --against <提交>    再查行为：和那个提交比，删改了已有测试、放宽了限制，做这件事的那个提交要在说明里单独写一行：
                                       「行为变更：原来怎样，现在怎样」，或者行为没变、只动测试写法时「测试调整：为什么」
  scripts/guard.py --tighten           依赖和大小变好以后，把 modules.json 里的旧例外收紧（只会收紧）
  scripts/guard.py --tests <提交>      打印改动涉及的模块对应哪几项测试（scripts/test.sh --changed 用）

规则写在 scripts/modules.json。依赖按顶层声明的名字认，不是编译器级别的分析。
"""
import collections, json, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONFIG = ROOT / "scripts/modules.json"
DECL = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*((?:\w+ )*)(?:class|struct|enum|protocol|actor|typealias|func|let|var)\s+(\w+)", re.M)
DECLARED = re.compile(r"^(行为变更|测试调整)[：:]\s*\S", re.M)
TRIVIAL = re.compile(r"^\s*(//.*|#.*|import \w+|[\]\[(){},]*)\s*$")   # 删了也不影响查什么的行


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), "-c", "core.quotepath=off", *args], check=True, capture_output=True, text=True).stdout


def code_only(text):
    """去掉注释和字符串里的字，留下字符串插值里的代码。"""
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r'""".*?"""', '""', text, flags=re.S)
    text = re.sub(r'"(?:\\.|[^"\\\n])*"', lambda m: " ".join(re.findall(r'\\\(([^"]*?)\)', m.group(0))) or '""', text)
    return re.sub(r"//.*", "", text)


def scan():
    paths = {}
    for p in sorted((ROOT / "Sources").rglob("*.swift")):
        if p.name in paths:
            sys.exit(f"✗ 两个源码文件重名：{paths[p.name].relative_to(ROOT)} 和 {p.relative_to(ROOT)}")
        paths[p.name] = p
    raw = {n: p.read_text(encoding="utf-8") for n, p in paths.items()}
    code = {n: code_only(t) for n, t in raw.items()}
    owners = collections.defaultdict(set)
    for name, text in code.items():
        for m in DECL.finditer(text):
            if "private" not in m.group(1):
                owners[m.group(2)].add(name)
    owner = {k: next(iter(v)) for k, v in owners.items() if len(v) == 1 and len(k) > 3}
    edges = collections.defaultdict(set)
    for name, text in code.items():
        nested = set(re.findall(r"^\s+(?:\w+ )*(?:class|struct|enum|protocol|typealias) (\w+)", text, re.M))   # 文件里自己有同名的嵌套类型
        for token in set(re.findall(r"(?<![.\w])[A-Za-z_]\w+", text)) - nested:
            target = owner.get(token)
            if target and target != name:
                edges[(name, target)].add(token)
    return raw, edges


def structure(cfg, raw, edges, tighten):
    bad, modules, home = [], cfg["modules"], {}
    for mod, spec in modules.items():
        for f in spec["files"]:
            if f in home:
                bad.append(f"{f} 同时写在 {home[f]} 和 {mod} 里")
            home[f] = mod
    for f in sorted(raw.keys() - home.keys()):
        bad.append(f"新文件 {f} 还没归到模块：在 scripts/modules.json 里选一个")
    for f in sorted(home.keys() - raw.keys()):
        bad.append(f"modules.json 里的 {f} 已经不在了，删掉那一项")

    old_up, old_side = set(cfg["legacyUpward"]), set(cfg["sameLayer"])
    seen_up, seen_side = set(), set()
    for (a, b), names in sorted(edges.items()):
        if a not in home or b not in home or home[a] == home[b]:
            continue
        la, lb = modules[home[a]]["layer"], modules[home[b]]["layer"]
        what = "、".join(sorted(names)[:4])
        if la < lb:
            key = f"{a} -> {b}"
            seen_up.add(key)
            if key not in old_up:
                bad.append(f"反向依赖：{a}（{home[a]}，第 {la} 层）用到了 {b}（{home[b]}，第 {lb} 层）的 {what}。把共用的部分下移，或者由上层传进来")
        elif la == lb:
            key = f"{home[a]} -> {home[b]}"
            seen_side.add(key)
            if key not in old_side:
                bad.append(f"同层新依赖：{a} 用到了 {b} 的 {what}（{key}）")

    for f, text in raw.items():
        mod = home.get(f)
        if mod and modules[mod].get("pure") and (m := re.search(r"^\s*(?:@\w+\s+)*import (?:\w+ )?(Cocoa|AppKit|SwiftUI|WebKit)\b", text, re.M)) and f not in cfg["legacyImpure"]:
            bad.append(f"{f} 在纯规则模块 {mod} 里，不能 import {m.group(1)}")

    limit, caps, sizes = cfg["maxLines"], cfg["legacyLines"], {f: t.count("\n") for f, t in raw.items()}
    for f, n in sizes.items():
        cap = caps.get(f, limit)
        if n > cap:
            bad.append(f"{f} 有 {n} 行，上限 {cap}。新逻辑写进新文件，别再往里加")

    if tighten:
        cfg["legacyUpward"] = sorted(old_up & seen_up)
        cfg["sameLayer"] = sorted(old_side & seen_side)
        cfg["legacyLines"] = {f: min(c, sizes[f]) for f, c in sorted(caps.items()) if sizes.get(f, 0) > limit}
        CONFIG.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    else:
        for key in sorted((old_up - seen_up) | (old_side - seen_side)):
            bad.append(f"「{key}」这条依赖已经没了：运行 scripts/guard.py --tighten 把例外删掉，免得再长回来")
    return bad, len(seen_up)


def loosened(old, new):
    """modules.json 放宽了哪些限制。"""
    out = {f"新增例外 {k}：{x}" for k in ("legacyUpward", "sameLayer", "legacyImpure") for x in set(new[k]) - set(old[k])}
    out |= {f"{f} 的行数上限放宽到 {c}" for f, c in new["legacyLines"].items() if c > old["legacyLines"].get(f, old["maxLines"])}
    if new["maxLines"] > old["maxLines"]:
        out.add(f"行数上限放宽到 {new['maxLines']}")
    before = {f: s for s in old["modules"].values() for f in s["files"]}
    for name, spec in new["modules"].items():
        was = old["modules"].get(name)
        if was and was["layer"] != spec["layer"]:
            out.add(f"模块 {name} 从第 {was['layer']} 层改到第 {spec['layer']} 层")
        if was and was.get("pure") and not spec.get("pure"):
            out.add(f"模块 {name} 不再要求是纯规则")
        for f in spec["files"]:
            if f in before and (before[f]["layer"] != spec["layer"] or (before[f].get("pure") and not spec.get("pure"))):
                out.add(f"{f} 换到了第 {spec['layer']} 层的 {name}")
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
        elif file and line[:1] in "+-" and not file.endswith(("counts.txt", ".md")) and not TRIVIAL.match(line[1:]):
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


def behaviour(base):
    """返回（没人声明的，声明过的）。谁改的谁声明：别的提交里写的不算数。"""
    try:
        base = git("merge-base", base, "HEAD").strip()
    except subprocess.CalledProcessError:   # 新分支第一次推送、强推之后，原来那个提交找不到
        print("▸ 找不到要比的提交，改成和上一个提交比")
        base = git("rev-parse", "HEAD^").strip()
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
        for spec in cfg["modules"].values():
            if p.parts[0] == "Sources" and p.name in spec["files"]:
                if spec["layer"] == 0:
                    return {"ALL"}   # 底座谁都在用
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
    raw, edges = scan()
    bad, upward = structure(cfg, raw, edges, "--tighten" in args)
    if args[:1] == ["--against"]:
        missing, declared = behaviour(args[1])
        show = lambda c: [f"{f}：{what[:100]}" for f, what in sorted(c)[:12]] + ([f"……一共 {len(c)} 处"] if len(c) > 12 else [])
        if declared:
            print("▸ 声明过的改动，评审时重点看：", *show(declared), sep="\n    ")
        if missing:
            bad += show(missing) + ["以上删改了已有测试或放宽了限制，做这件事的提交没有声明。有意的：在那个提交的说明里单独写一行「行为变更：原来怎样，现在怎样」（行为没变就写「测试调整：为什么」）。不是有意的：改回去"]
    if bad:
        print(f"✗ 护栏没过（{len(bad)} 处）", *bad, sep="\n    ", file=sys.stderr)
        return 1
    print(f"✓ 护栏通过：{len(raw)} 个文件，{len(edges)} 条依赖，还剩 {upward} 条反向依赖要还")
    return 0


if __name__ == "__main__":
    sys.exit(main())
