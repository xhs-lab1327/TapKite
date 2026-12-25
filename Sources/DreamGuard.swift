// DreamGuard.swift — 后台整理那一轮的「护栏」：都是纯函数或可注入的小件，DreamTests 直接测
//
// - ShellCheck：一条 shell 命令会做什么（只在允许的目录里写 / 只读地看了别处 / 可能对外）。权限自动应答和运行说明都按它，
//   heredoc 的正文、引号里的字不当命令看（以前 cat > ~/tapkite/memory/x.md <<EOF … 正文里有一行以 open 开头，就被当成「可能对外」）；
//   不认识的命令行工具（聊天、文档这类服务的客户端，核实事项、看谁找过你时用）按子命令分：查询算只读地看了一眼，发送 / 新建 / 修改 / 删除的算对外
// - DreamPolicy：整理会话的权限请求怎么自动答：写文件只放行记忆、事项、日报、技能草稿、这一轮的临时目录；命令按 ShellCheck，
//   可能对外的、往别处写的一律拒；只读地看别处要过核实的预算（CheckMeter）。读文件、搜索、打开网页在 ACP 那层已经自动放行；
//   碰到其它 Agent 的会话记录（~/.claude/projects、~/.codex/sessions）的请求一律拒（其它项目的摘录由 TapKite 放进 agents.md）；
//   「其它项目的进展」开着时，用户没勾的项目目录（DreamScope.offLimits）一律不看。勾了的项目照同一套只读规矩查交付到哪一步
//   （git log / status / branch / worktree list，gh / glab 的 view、list），预算在事项核实之外按可以查证的项目数另加一点（DreamBudget）
// - DreamActions：运行说明里的三类动作：往允许的目录写（不算、不报）、只读地看了别处（如实列出「查了哪些地方」）、
//   真正可能对外的（发消息、提交、推送、驱动别的应用、往允许范围外写），外加被拦下的
// - DreamBudget / CheckMeter / DreamWatch：一晚的预算（核实几件、每件几步、多长时间）、总时长和「多久没有任何进展」的上限（按墙上时间算：
//   电脑睡着时 DispatchTime 不走，以前 40 分钟的看门狗睡一觉变成了 2 小时 40 分钟）
// - DreamPreflight：开始前确认后端能用、网络通（解析得了后端的域名），不通不开会话
// - DreamSchedule：每分钟看一次该做什么（打开汇报 / 告诉用户昨天没做成 / 开始整理 / 等），失败了过一会儿再试、当天最多几次、
//   直到当天结束都没成才说一次
import Foundation

// MARK: - 一条命令会做什么

/// 一条 shell 命令（或它里面的一段）的效果
enum ShellEffect: Equatable {
    /// 没有对外的效果：只在本机算算、读 ~/tapkite 里的东西
    case local
    /// 只往允许的目录里写
    case write
    /// 只读地看了别处（路径、仓库、网址；带上怎么看的）
    case look([String])
    /// 可能对外 / 超出整理范围（原因）
    case outward(String)

    /// 几段合起来：有一段对外就对外；否则看了别处就算看；否则写过就算写
    static func merge(_ effects: [ShellEffect]) -> ShellEffect {
        if let o = effects.first(where: { if case .outward = $0 { return true } else { return false } }) { return o }
        let places = effects.flatMap { e -> [String] in if case .look(let p) = e { return p } else { return [] } }
        if !places.isEmpty { var seen = Set<String>(); return .look(places.filter { seen.insert($0).inserted }) }
        return effects.contains(.write) ? .write : .local
    }
}

/// 允许写的范围、~/tapkite 在哪（读 ~/tapkite 里的东西不算「去别处看」）
struct DreamScope: Equatable {
    /// 允许写的目录（绝对路径）
    var allowed: [String]
    /// ~/tapkite（AgentMemory.root）
    var root: String
    /// 用户主目录（展开 ~）
    var home: String = NSHomeDirectory()
    /// 不许看的目录：「其它项目的进展」里用户没勾的项目（项目根；关着时为空）
    var offLimits: [String] = []
    /// 本轮的私有目录不混入通用路径白名单，路径别名与 Claude 授权取同一组。
    var privateDirectory: ACPPrivateDirectory? = nil

    func expand(_ p: String) -> String {
        var t = p
        if t == "~" { t = home } else if t.hasPrefix("~/") { t = home + String(t.dropFirst(1)) }
        return t
    }

    /// 规整成绝对路径（相对路径按 cwd）；不像路径的给 nil
    func absolute(_ p: String, cwd: String) -> String? {
        let t = expand(p.trimmingCharacters(in: .whitespaces))
        guard !t.isEmpty, !t.hasPrefix("-") else { return nil }
        let full = t.hasPrefix("/") ? t : (cwd as NSString).appendingPathComponent(t)
        return URL(fileURLWithPath: full).standardizedFileURL.path
    }

    static func inside(_ path: String, _ dir: String) -> Bool {
        let d = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
        return path == d || path.hasPrefix(d + "/")
    }

    func isAllowed(_ abs: String) -> Bool {
        if ["/dev/null", "/dev/stdout", "/dev/stderr"].contains(abs) { return true }
        if let dir = privateDirectory, let base = dir.paths.first(where: { Self.inside(abs, $0) }) {
            guard dir.isValid else { return false }
            // 只检查现有路径段。daily.json 可以还没创建，但不能经过指向别处的链接。
            var path = base
            for component in abs.dropFirst(base.count).split(separator: "/") {
                guard component != ".." else { return false }
                path += "/" + component
                var info = stat()
                if lstat(path, &info) == 0 {
                    if info.st_mode & S_IFMT == S_IFLNK { return false }
                } else if errno != ENOENT { return false }
            }
            return true
        }
        return allowed.contains { Self.inside(abs, $0) || Self.inside("/private" + abs, $0) || Self.inside(abs, "/private" + $0) }
    }

    /// ~/tapkite 里、或者允许的目录里（读这些是整理本身在做的事，不算去别处看）
    func isOwn(_ abs: String) -> Bool { Self.inside(abs, root) || isAllowed(abs) }

    /// 落在没勾的项目里：给出那个项目根（/private/var 和 /var 当成一样）
    func offLimit(_ abs: String) -> String? {
        offLimits.first { Self.inside(abs, $0) || Self.inside("/private" + abs, $0) || Self.inside(abs, "/private" + $0) }
    }

    /// 一段字（权限请求的标题、命令、路径）里提到了没勾的项目（绝对路径或 ~/ 的写法，后面紧跟 / 、空白、引号或结尾才算）
    func mentionsOffLimits(_ text: String) -> String? {
        for root in offLimits {
            let forms = [root, pretty(root)].filter { $0 != "~" }
            for f in forms {
                var from = text.startIndex
                while let r = text.range(of: f, range: from..<text.endIndex) {
                    let next = r.upperBound < text.endIndex ? text[r.upperBound] : " "
                    if "/ \t\n\"')`;&|".contains(next) { return root }
                    from = r.upperBound
                }
            }
        }
        return nil
    }

    /// 拦下时的原因
    func offLimitsReason(_ root: String) -> String { "没勾进日报的项目，不看：" + pretty(root) }

    /// 写进运行说明的样子：主目录换回 ~
    func pretty(_ abs: String) -> String {
        abs == home ? "~" : abs.hasPrefix(home + "/") ? "~" + abs.dropFirst(home.count) : abs
    }
}

enum ShellCheck {
    /// 一定对外 / 动到别的应用的程序
    static let outwardPrograms: Set<String> = ["ssh", "scp", "sftp", "nc", "ncat", "telnet", "ftp", "osascript", "open",
                                               "sendmail", "mail", "mailx", "mutt", "shortcuts", "automator", "lp", "lpr",
                                               "killall", "kill", "pkill", "launchctl", "shutdown", "reboot", "sudo",
                                               "docker", "kubectl", "terraform", "say", "afplay", "pbcopy"]
    /// 改动本机环境的（装东西、构建、发布）：子命令不在只读清单里就算对外
    static let toolPrograms: [String: Set<String>] = [
        "brew": ["list", "info", "search", "outdated", "--version", "config", "deps", "leaves"],
        "npm": ["view", "ls", "list", "info", "search", "outdated", "--version", "-v", "config", "root", "prefix"],
        "pnpm": ["view", "ls", "list", "info", "outdated", "--version"],
        "yarn": ["info", "list", "why", "--version"],
        "pip": ["list", "show", "freeze", "--version", "search"],
        "pip3": ["list", "show", "freeze", "--version", "search"],
        "gem": ["list", "info", "search", "--version"],
        "cargo": ["--version", "tree", "metadata", "search"],
        "make": ["-n", "--dry-run", "--version"],
        "xcodebuild": ["-list", "-version", "-showsdks"],
        "swift": ["--version", "-version"],
        "defaults": ["read", "read-type", "domains", "find"],
    ]
    /// 只读地看的程序：参数里的路径在 ~/tapkite 外面就算「去别处看了」
    static let readers: Set<String> = ["cat", "head", "tail", "less", "more", "wc", "file", "stat", "ls", "find", "grep", "egrep",
                                       "fgrep", "rg", "ag", "du", "tree", "md5", "shasum", "sha256sum", "diff", "cmp", "jq",
                                       "plutil", "mdls", "mdfind", "xattr", "strings", "hexdump", "xxd", "od", "nl", "sed",
                                       "awk", "sort", "uniq", "cut", "column", "readlink", "realpath", "basename", "dirname",
                                       "pdftotext", "textutil", "sqlite3", "unzip", "zipinfo", "tar", "iconv", "base64", "comm"]
    /// 什么都不碰的
    static let harmless: Set<String> = ["echo", "printf", "date", "cal", "true", "false", "test", "[", "pwd", "which", "type",
                                        "whoami", "id", "uname", "sleep", "seq", "yes", "expr", "bc", "tr", "rev", "fold",
                                        "paste", "join", "export", "set", "unset", "read", "wait", "local", "return", "exit",
                                        "hostname", "sw_vers", "uptime", "printenv", "command", "hash", "alias", "source", "."]
    /// 写东西的：参数里的路径都要在允许的目录里
    static let writers: Set<String> = ["rm", "rmdir", "mv", "cp", "touch", "mkdir", "ln", "chmod", "chown", "tee", "truncate",
                                       "install", "ditto", "dd", "rsync", "trash", "srm", "shred", "chflags", "setfile"]
    static let interpreters: Set<String> = ["python", "python3", "node", "ruby", "perl", "php", "bun", "deno", "swift", "lua", "Rscript"]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh"]

    /// git 的只读子命令；push 等一定对外；其余改仓库（在允许的目录里改可以，别处的仓库不行）
    static let gitRead: Set<String> = ["log", "status", "show", "diff", "rev-parse", "ls-files", "ls-tree", "describe", "shortlog",
                                       "blame", "cat-file", "reflog", "whatchanged", "grep", "count-objects", "for-each-ref",
                                       "name-rev", "merge-base", "rev-list", "version", "help", "show-ref", "check-ignore", "var"]
    static let gitNetwork: Set<String> = ["push", "send-email", "request-pull", "fetch", "pull", "clone", "remote-update", "svn"]

    /// 分析一条命令。cwd：命令开始时的目录（整理会话的 cwd 是 ~/tapkite）
    static func classify(_ cmd: String, scope: DreamScope, cwd: String) -> ShellEffect {
        var cwd = cwd
        var effects: [ShellEffect] = []
        let (segments, nested) = split(stripHeredocs(cmd))
        for n in nested { effects.append(classify(n, scope: scope, cwd: cwd)) }
        for seg in segments { effects.append(segment(seg, scope: scope, cwd: &cwd)) }
        return ShellEffect.merge(effects)
    }

    // MARK: 拆命令

    /// 一段命令：词、重定向（> >> 2> &> 的目标、< 的来源）
    struct Segment: Equatable {
        var words: [String] = []
        var writes: [String] = []
        var reads: [String] = []
        var isEmpty: Bool { words.isEmpty && writes.isEmpty && reads.isEmpty }
    }

    /// heredoc 的正文去掉（<<EOF / <<'EOF' / <<-EOF 到单独一行的 EOF）：正文是写进文件的内容，不是命令
    static func stripHeredocs(_ cmd: String) -> String {
        let rx = try! Regex("<<-?\\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\\1")
        var out: [String] = []
        var waiting: [(word: String, dash: Bool)] = []
        for line in cmd.components(separatedBy: "\n") {
            if let w = waiting.first {
                let t = w.dash ? line.trimmingCharacters(in: CharacterSet(charactersIn: "\t ")) : line
                if t == w.word { waiting.removeFirst() }
                continue
            }
            out.append(line)
            // 引号里的 << 不算（echo "a << b"）：先把引号里的去掉再找
            let bare = maskQuotes(line)
            for m in bare.matches(of: rx) {
                let s = String(bare[m.range])
                let word = s.replacingOccurrences(of: "<<-", with: "").replacingOccurrences(of: "<<", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t'\""))
                waiting.append((word, s.hasPrefix("<<-")))
            }
        }
        return out.joined(separator: "\n")
    }

    /// 引号里的字换成 _（只用来找 heredoc 的记号）
    private static func maskQuotes(_ s: String) -> String {
        var out = "", q: Character? = nil
        for c in s {
            if let open = q { out.append(c == open ? c : "_"); if c == open { q = nil }; continue }
            if c == "'" || c == "\"" { q = c }
            out.append(c)
        }
        return out
    }

    /// 按 ; && || | & 换行、( ) 切成几段，引号照 shell 的规矩去掉；$( … ) 和反引号里的命令（包括双引号里的）另外拿出来分析
    static func split(_ cmd: String) -> (segments: [Segment], nested: [String]) {
        var segs: [Segment] = [], nested: [String] = []
        var cur = Segment(), word = "", inWord = false
        var pendingRedirect: String?        // ">" 或 "<"：下一个词是重定向的目标 / 来源
        let chars = Array(cmd)
        var i = 0
        func endWord() {
            guard inWord else { return }
            if let r = pendingRedirect {
                if r == ">" { cur.writes.append(word) } else { cur.reads.append(word) }
                pendingRedirect = nil
            } else {
                cur.words.append(word)
            }
            word = ""; inWord = false
        }
        func endSegment() { endWord(); if !cur.isEmpty { segs.append(cur) }; cur = Segment() }
        /// 从 j（指向 "(" 之后）找到配对的 ")"，返回里面的字和 ")" 之后的位置
        func grabParen(_ start: Int) -> (String, Int) {
            var depth = 1, j = start, q: Character? = nil
            while j < chars.count {
                let c = chars[j]
                if let open = q { if c == open { q = nil } } else if c == "'" || c == "\"" { q = c } else if c == "(" { depth += 1 } else if c == ")" {
                    depth -= 1
                    if depth == 0 { return (String(chars[start..<j]), j + 1) }
                }
                j += 1
            }
            return (String(chars[start...]), chars.count)
        }
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "'":
                inWord = true
                i += 1
                while i < chars.count, chars[i] != "'" { word.append(chars[i]); i += 1 }
                i += 1
                continue
            case "\"":
                inWord = true
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count { word.append(chars[i + 1]); i += 2; continue }
                    if chars[i] == "$", i + 1 < chars.count, chars[i + 1] == "(" {
                        let (inner, next) = grabParen(i + 2); nested.append(inner); i = next; continue
                    }
                    if chars[i] == "`" {
                        var j = i + 1; var inner = ""
                        while j < chars.count, chars[j] != "`" { inner.append(chars[j]); j += 1 }
                        nested.append(inner); i = j + 1; continue
                    }
                    word.append(chars[i]); i += 1
                }
                i += 1
                continue
            case "\\":
                if i + 1 < chars.count { inWord = true; if chars[i + 1] != "\n" { word.append(chars[i + 1]) } }
                i += 2
                continue
            case "$" where i + 1 < chars.count && chars[i + 1] == "(":
                let (inner, next) = grabParen(i + 2)
                nested.append(inner)
                inWord = true; word.append("_")      // 占个位：$(…) 的结果当一个词
                i = next
                continue
            case "`":
                var j = i + 1; var inner = ""
                while j < chars.count, chars[j] != "`" { inner.append(chars[j]); j += 1 }
                nested.append(inner)
                inWord = true; word.append("_")
                i = j + 1
                continue
            case " ", "\t":
                endWord()
            case "\n", ";", "(", ")":
                endSegment()
            case "|", "&":
                // &> 、>& 是重定向，|& 是管道
                if c == "&", i + 1 < chars.count, chars[i + 1] == ">" { endWord(); pendingRedirect = ">"; i += 2; if i < chars.count, chars[i] == ">" { i += 1 }; continue }
                endSegment()
                if i + 1 < chars.count, chars[i + 1] == c { i += 1 }
            case ">", "<":
                // 2>&1 这类合并输出：不是写文件
                if c == ">", i + 1 < chars.count, chars[i + 1] == "&" {
                    endWordDropFD(&word, &inWord)
                    i += 2
                    while i < chars.count, chars[i].isNumber || chars[i] == "-" { i += 1 }
                    continue
                }
                // 2> 里的 2 是文件描述符，不是一个词
                endWordDropFD(&word, &inWord)
                endWord()
                pendingRedirect = c == ">" ? ">" : "<"
                if c == "<", i + 1 < chars.count, chars[i + 1] == "<" {
                    // <<<（here-string）、<<EOF（heredoc，正文已经去掉了）：后面那个词不是文件
                    pendingRedirect = nil
                    i += 2
                    if i < chars.count, chars[i] == "<" { i += 1 }
                    if i < chars.count, chars[i] == "-" { i += 1 }
                    // 跳过分隔词
                    while i < chars.count, chars[i] == " " { i += 1 }
                    while i < chars.count, !" \t\n;|&".contains(chars[i]) { i += 1 }
                    continue
                }
                i += 1
                if i < chars.count, chars[i] == ">" || chars[i] == "|" { i += 1 }
                continue
            default:
                inWord = true
                word.append(c)
            }
            i += 1
        }
        endSegment()
        return (segs, nested)
    }

    /// 重定向前面紧挨着的数字（2>、1>）是文件描述符：去掉
    private static func endWordDropFD(_ word: inout String, _ inWord: inout Bool) {
        if inWord, !word.isEmpty, word.allSatisfy(\.isNumber) { word = ""; inWord = false }
    }

    // MARK: 一段

    static func segment(_ seg: Segment, scope: DreamScope, cwd: inout String) -> ShellEffect {
        var effects: [ShellEffect] = []
        // 重定向：写到哪、从哪读
        for w in seg.writes {
            guard let p = scope.absolute(w, cwd: cwd) else { continue }
            effects.append(scope.isAllowed(p) ? .write : .outward("写到允许范围外：" + scope.pretty(p)))
        }
        for r in seg.reads {
            guard let p = scope.absolute(r, cwd: cwd) else { continue }
            if let off = scope.offLimit(p) { effects.append(.outward(scope.offLimitsReason(off))) }
            else if !scope.isOwn(p) { effects.append(.look([scope.pretty(p)])) }
        }
        var words = seg.words
        // VAR=1、env、time、nohup、exec、xargs 这类前缀跳过（sudo 本身就算对外）
        while let w = words.first, (w.contains("=") && !w.hasPrefix("-") && !w.hasPrefix("/")) || ["env", "command", "time", "nohup", "exec", "xargs", "nice", "caffeinate"].contains(w) {
            words.removeFirst()
            if w == "xargs" { while let f = words.first, f.hasPrefix("-") { words.removeFirst() } }
        }
        // shell 的关键字不是程序：do / then / else / if / while 后面跟着的才是真正的命令（照样分析——以前 then rm … 被当成一个叫 then 的程序放行）；
        // for x in … / case … / fi / done / esac 这几段只是结构（for 后面那串是数据）
        while let w = words.first, ["do", "then", "else", "elif", "if", "while", "until", "!", "{"].contains(w) { words.removeFirst() }
        if let w = words.first, ["for", "select", "case", "fi", "done", "esac", "}", "function"].contains(w) { return ShellEffect.merge(effects) }
        guard let first = words.first else { return ShellEffect.merge(effects) }
        let prog = (first as NSString).lastPathComponent
        let args = Array(words.dropFirst())
        effects.append(program(prog, args, scope: scope, cwd: &cwd, raw: words.joined(separator: " ")))
        return ShellEffect.merge(effects)
    }

    /// 参数里像路径的（带 / 或 ~ 开头、. 开头），规整成绝对路径
    private static func paths(_ args: [String], scope: DreamScope, cwd: String) -> [String] {
        args.filter { !$0.hasPrefix("-") && ($0.contains("/") || $0.hasPrefix("~") || $0.hasPrefix(".")) && !$0.contains("://") }
            .compactMap { scope.absolute($0, cwd: cwd) }
    }

    private static func urls(_ args: [String]) -> [String] {
        args.filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
    }

    private static func lookAt(_ ps: [String], scope: DreamScope, how: String) -> ShellEffect {
        if let off = ps.lazy.compactMap(scope.offLimit).first { return .outward(scope.offLimitsReason(off)) }
        let outside = ps.filter { !scope.isOwn($0) }
        guard !outside.isEmpty else { return .local }
        return .look(outside.map { scope.pretty($0) + "（\(how)）" })
    }

    private static func program(_ prog: String, _ args: [String], scope: DreamScope, cwd: inout String, raw: String) -> ShellEffect {
        let short = String(raw.prefix(60))
        switch prog {
        case "cd", "pushd":
            if let d = args.first(where: { !$0.hasPrefix("-") }), let p = scope.absolute(d, cwd: cwd) { cwd = p } else if args.isEmpty { cwd = scope.home }
            return .local
        case "popd":
            return .local
        case "git":
            return git(args, scope: scope, cwd: cwd, raw: short)
        case "curl":
            return curl(args, scope: scope, cwd: cwd, raw: short)
        case "wget":
            // 只认把内容打到屏幕上的（-O -、-qO-）和 --spider；别的会把文件存到当前目录
            let toStdout = args.contains { $0 == "-O-" || $0 == "-qO-" || $0.hasSuffix("O-") } || zip(args, args.dropFirst()).contains { $0.0 == "-O" && $0.1 == "-" }
            if (toStdout || args.contains("--spider")), !args.contains(where: { $0.hasPrefix("--post") || $0 == "--method" }) {
                return .look(urls(args).map { $0 + "（打开网页）" })
            }
            return .outward("运行 " + short)
        case "gh", "glab":
            if let off = scope.offLimit(cwd) { return .outward(scope.offLimitsReason(off)) }
            return forge(prog, args, raw: short)
        case "rsync":
            if args.contains(where: { $0.contains(":") && !$0.hasPrefix("-") }) { return .outward("运行 " + short) }
            return write(args, prog: prog, scope: scope, cwd: cwd)
        case _ where shells.contains(prog):
            // sh -c "…"：里面那条照样分析；跑脚本文件看脚本在哪
            if let i = args.firstIndex(of: "-c"), i + 1 < args.count { return classify(args[i + 1], scope: scope, cwd: cwd) }
            let ps = paths(args, scope: scope, cwd: cwd)
            return ps.allSatisfy(scope.isOwn) ? .local : .outward("运行 " + short)
        case _ where interpreters.contains(prog):
            // 脚本里自己发网络请求、或者带着网址去起别的程序：不知道是读是写，按对外算。
            // 只是把带网址的字写进文件（事项里的文档链接、日报里的地址）不算：以前凡是带网址的脚本都记成「可能对外」，
            // 用脚本写事项文件的后端每一轮都被冤枉一次
            if scriptReachesOut(raw) { return .outward("运行 " + short) }
            return .local
        case _ where outwardPrograms.contains(prog):
            return .outward("运行 " + short)
        case _ where toolPrograms[prog] != nil:
            let sub = args.first { !$0.hasPrefix("-") || toolPrograms[prog]!.contains($0) } ?? ""
            return toolPrograms[prog]!.contains(sub) || args.isEmpty ? .local : .outward("运行 " + short)
        case _ where writers.contains(prog):
            return write(args, prog: prog, scope: scope, cwd: cwd)
        case _ where (prog == "sed" || prog == "perl") && args.contains(where: { $0.hasPrefix("-i") }):
            // 原地改文件：改的是脚本后面那几个文件（-e / -f 后面跟的是脚本；没写 -e 时第一个参数是脚本）
            var rest: [String] = [], skip = false
            for a in args {
                if skip { skip = false; continue }
                if a == "-e" || a == "-f" { skip = true; continue }
                if a.hasPrefix("-") || a.isEmpty { continue }
                rest.append(a)
            }
            let files = args.contains("-e") || args.contains("-f") ? rest : Array(rest.dropFirst())
            return write(files, prog: prog, scope: scope, cwd: cwd)
        case "find":
            if args.contains(where: { ["-delete", "-exec", "-execdir", "-ok", "-fprint", "-fls"].contains($0) }) {
                let ps = paths(args, scope: scope, cwd: cwd)
                return ps.allSatisfy(scope.isAllowed) && !ps.isEmpty ? .write : .outward("运行 " + short)
            }
            return lookAt(paths(args, scope: scope, cwd: cwd), scope: scope, how: "列文件")
        case "sqlite3":
            let lower = raw.lowercased()
            if ["insert", "update ", "delete", "drop ", "create ", "alter ", "replace", ".import", "vacuum"].contains(where: lower.contains) { return .outward("运行 " + short) }
            return lookAt(paths(args, scope: scope, cwd: cwd), scope: scope, how: "读数据库")
        case "tar", "unzip":
            // 解包会往当前目录写：只认列内容的
            let listing = prog == "unzip" ? args.contains("-l") || args.contains("-p") : args.contains { $0.hasPrefix("-") && $0.contains("t") && !$0.contains("x") && !$0.contains("c") }
            if !listing { return cwdWrite(scope: scope, cwd: cwd, raw: short) }
            return lookAt(paths(args, scope: scope, cwd: cwd), scope: scope, how: "看压缩包")
        case "textutil", "pdftotext":
            // 会写出一个文件（textutil -convert、pdftotext 不带 - 的输出）：写到哪看最后一个参数 / 和输入同目录
            if prog == "pdftotext", args.last == "-" { return lookAt(paths(args, scope: scope, cwd: cwd), scope: scope, how: "读文件") }
            if prog == "textutil", !args.contains(where: { $0 == "-convert" }) { return lookAt(paths(args, scope: scope, cwd: cwd), scope: scope, how: "读文件") }
            let ps = paths(args, scope: scope, cwd: cwd)
            return ps.allSatisfy(scope.isAllowed) && !ps.isEmpty ? .write : .outward("运行 " + short)
        case _ where readers.contains(prog):
            let how = prog == "ls" || prog == "tree" || prog == "du" ? "列文件" : "读文件"
            return lookAt(paths(args, scope: scope, cwd: cwd), scope: scope, how: how)
        case _ where harmless.contains(prog):
            return .local
        default:
            // 不认识的程序：-o / --output 写到允许范围外的算对外
            for (a, b) in zip(args, args.dropFirst()) where ["-o", "--output", "--out", "--outdir"].contains(a) {
                if let p = scope.absolute(b, cwd: cwd), !scope.isAllowed(p) { return .outward("写到允许范围外：" + scope.pretty(p)) }
            }
            // 多半是聊天、文档、网盘这类服务的命令行客户端（核实事项、看谁找过你时用）：子命令像是发送 / 新建 / 修改 / 删除的算对外，拦下；
            // 别的算只读地看了一眼，记进「查了哪些地方」、占核实的预算（以前一律当本地的计算放行，发消息的子命令也拦不住）
            let subs = subcommands(args)
            if mutatingVerb(subs) != nil { return .outward("运行 " + short) }
            return .look([([prog] + subs.prefix(1)).joined(separator: " ") + "（命令行）"])
        }
    }

    /// 解释器脚本里自己发网络请求的写法
    static let scriptNetworkWords = ["urllib", "urlopen", "requests.get(", "requests.post(", "requests.put(", "requests.request(", "import requests",
                                     "http.client", "httpx", "aiohttp", "socket", "smtplib", "ftplib", "webbrowser", "fetch(", "XMLHttpRequest",
                                     "WebSocket", "node:http", "require('http", "require(\"http", "axios", "Net::HTTP", "open-uri", "LWP::",
                                     "HTTP::Tiny", "curl_exec", "URLSession"]
    /// 解释器脚本里起别的程序的写法（带着网址时才算：不知道那个程序拿网址去做什么）
    static let scriptProcessWords = ["subprocess", "os.system", "os.popen", "child_process", "execSync", "spawn(", "system(", "popen("]

    /// 解释器的那条命令会不会自己去碰网络：出现了发请求的写法；或者脚本里有网址、又起了别的程序
    static func scriptReachesOut(_ raw: String) -> Bool {
        if scriptNetworkWords.contains(where: raw.contains) { return true }
        guard raw.contains("http://") || raw.contains("https://") else { return false }
        return scriptProcessWords.contains(where: raw.contains)
    }

    /// 不认识的命令行工具的子命令：前两个不带 - 的参数里像名字的（不是路径、网址、长串的值）
    static func subcommands(_ args: [String]) -> [String] {
        Array(args.filter { a in
            !a.hasPrefix("-") && !a.contains("/") && !a.hasPrefix("~") && !a.hasPrefix(".") && !a.contains("=") && a.count <= 40
                && a.unicodeScalars.allSatisfy { $0.isASCII }
        }.prefix(2))
    }

    /// 会改东西 / 发东西的动词（子命令按 : - _ . 拆开后整词相等才算：messages 不是 message，im:messages、docs:get 都是看）
    static let mutatingVerbs: Set<String> = ["send", "post", "reply", "create", "new", "delete", "remove", "rm", "update", "write", "upload", "publish",
                                             "recall", "edit", "invite", "set", "add", "put", "patch", "insert", "import", "share", "join", "leave",
                                             "kick", "mute", "pin", "move", "mv", "copy", "rename", "restore", "comment", "approve", "merge", "close",
                                             "open", "push", "deploy", "run", "exec", "start", "stop", "kill", "install", "uninstall", "login", "logout"]

    static func mutatingVerb(_ subs: [String]) -> String? {
        for s in subs {
            for t in s.lowercased().split(whereSeparator: { ":-_.".contains($0) }) where mutatingVerbs.contains(String(t)) { return String(t) }
        }
        return nil
    }

    /// 写东西的程序：cp / mv / ln / install / ditto / rsync 只看最后一个（目标），别的每个路径都算写
    private static func write(_ args: [String], prog: String, scope: DreamScope, cwd: String) -> ShellEffect {
        var plain = args.filter { !$0.hasPrefix("-") && !$0.contains("://") }
        if prog == "dd" { plain = args.filter { $0.hasPrefix("of=") }.map { String($0.dropFirst(3)) } }
        if prog == "chmod" || prog == "chown" || prog == "chflags" { plain = Array(plain.dropFirst()) }   // 第一个是权限 / 用户
        let targets: [String]
        if ["cp", "mv", "ln", "install", "ditto", "rsync"].contains(prog) {
            targets = plain.last.map { [$0] } ?? []
            let sources = plain.dropLast().compactMap { scope.absolute($0, cwd: cwd) }
            // mv 也改了源（挪走了）：源也得在允许的目录里
            if prog == "mv", let bad = sources.first(where: { !scope.isAllowed($0) }) { return .outward("挪走了允许范围外的：" + scope.pretty(bad)) }
            var out: [ShellEffect] = []
            for t in targets {
                guard let p = scope.absolute(t, cwd: cwd) else { continue }
                out.append(scope.isAllowed(p) ? .write : .outward("写到允许范围外：" + scope.pretty(p)))
            }
            if prog != "mv" { out.append(lookAt(sources, scope: scope, how: "复制")) }
            return out.isEmpty ? .outward("运行 " + prog) : ShellEffect.merge(out)
        }
        targets = plain
        guard !targets.isEmpty else { return prog == "tee" ? .local : .outward("运行 " + prog) }
        for t in targets {
            guard let p = scope.absolute(t, cwd: cwd), scope.isAllowed(p) else { return .outward("写到允许范围外：" + scope.pretty(scope.absolute(t, cwd: cwd) ?? t)) }
        }
        return .write
    }

    /// 会往当前目录写的：当前目录在允许的范围里才行
    private static func cwdWrite(scope: DreamScope, cwd: String, raw: String) -> ShellEffect {
        scope.isAllowed(cwd) ? .write : .outward("写到允许范围外：" + scope.pretty(cwd))
    }

    private static func git(_ args: [String], scope: DreamScope, cwd: String, raw: String) -> ShellEffect {
        var dir = cwd
        var rest = args[...]
        // git -C <目录> / --git-dir=… / -c k=v 这些全局参数
        while let a = rest.first, a.hasPrefix("-") {
            rest = rest.dropFirst()
            if a == "-C", let d = rest.first { if let p = scope.absolute(d, cwd: dir) { dir = p }; rest = rest.dropFirst() }
            else if a == "-c", rest.first != nil { rest = rest.dropFirst() }
            else if a.hasPrefix("--git-dir=") || a.hasPrefix("--work-tree=") {
                if let p = scope.absolute(String(a.split(separator: "=", maxSplits: 1).last ?? ""), cwd: dir) { dir = p.hasSuffix("/.git") ? String(p.dropLast(5)) : p }
            }
        }
        guard let sub = rest.first else { return .local }
        let more = Array(rest.dropFirst())
        if gitNetwork.contains(sub) { return .outward("运行 " + raw) }
        if let off = scope.offLimit(dir) { return .outward(scope.offLimitsReason(off)) }
        if sub == "ls-remote" { return .look(more.filter { !$0.hasPrefix("-") }.prefix(1).map { $0 + "（git ls-remote）" } + (more.isEmpty ? [scope.pretty(dir) + "（git ls-remote）"] : [])) }
        var readOnly = gitRead.contains(sub)
        switch sub {
        case "branch": readOnly = more.allSatisfy { ["-a", "-r", "-v", "-vv", "--list", "-l", "--show-current", "--all", "--remotes", "--merged", "--no-merged", "--contains"].contains($0) }
        case "tag": readOnly = more.isEmpty || more.allSatisfy { ["-l", "--list", "-n"].contains($0) || $0.hasPrefix("--sort") || $0.hasPrefix("--contains") }
        case "remote": readOnly = more.isEmpty || more == ["-v"] || more.first == "get-url" || more.first == "show"
        case "config": readOnly = more.contains { ["--get", "--list", "-l", "--get-all", "--get-regexp"].contains($0) }
        case "stash": readOnly = more.first == "list" || more.first == "show"
        case "worktree": readOnly = more.first == "list"
        case "submodule": readOnly = more.isEmpty || more.first == "status"
        default: break
        }
        if readOnly { return scope.isOwn(dir) ? .local : .look([scope.pretty(dir) + "（git \(sub)）"]) }
        // 改仓库：只有允许的目录里的才行（记忆、事项是 TapKite 的仓库，Agent 本不该提交，但不算对外）
        return scope.isAllowed(dir) ? .write : .outward("改动仓库 \(scope.pretty(dir))：git \(sub)")
    }

    private static func curl(_ args: [String], scope: DreamScope, cwd: String, raw: String) -> ShellEffect {
        let sends: Set<String> = ["-d", "--data", "--data-raw", "--data-binary", "--data-urlencode", "-F", "--form", "--form-string",
                                  "-T", "--upload-file", "--json", "-u", "--user"]
        for (i, a) in args.enumerated() {
            if sends.contains(a) || sends.contains(where: { a.hasPrefix($0 + "=") }) { return .outward("运行 " + raw) }
            if a == "-X" || a == "--request" {
                let m = i + 1 < args.count ? args[i + 1].uppercased() : ""
                if m != "GET" && m != "HEAD" { return .outward("运行 " + raw) }
            }
            if a.hasPrefix("-X"), a.count > 2, !["-XGET", "-XHEAD"].contains(a.uppercased()) { return .outward("运行 " + raw) }
            if (a == "-o" || a == "--output"), i + 1 < args.count, let p = scope.absolute(args[i + 1], cwd: cwd), !scope.isAllowed(p) {
                return .outward("写到允许范围外：" + scope.pretty(p))
            }
            if a == "-O" || a == "--remote-name" { if !scope.isAllowed(cwd) { return .outward("写到允许范围外：" + scope.pretty(cwd)) } }
        }
        let u = urls(args)
        return u.isEmpty ? .local : .look(u.map { $0 + "（打开网页）" })
    }

    /// gh / glab：只认看东西的子命令
    private static func forge(_ prog: String, _ args: [String], raw: String) -> ShellEffect {
        let sub = args.first ?? ""
        let verb = args.dropFirst().first ?? ""
        if sub == "api" {
            let sends = args.contains { ["-f", "-F", "--field", "--raw-field", "--input"].contains($0) }
            let method = zip(args, args.dropFirst()).first { $0.0 == "-X" || $0.0 == "--method" }?.1.uppercased() ?? "GET"
            if sends || method != "GET" { return .outward("运行 " + raw) }
            return .look([(args.dropFirst().first { !$0.hasPrefix("-") } ?? "api") + "（\(prog) api）"])
        }
        let readVerbs: Set<String> = ["view", "list", "status", "diff", "checks", "ls"]
        if ["pr", "issue", "run", "repo", "release", "mr", "workflow", "ci", "pipeline"].contains(sub), readVerbs.contains(verb) {
            let target = args.dropFirst(2).first { !$0.hasPrefix("-") } ?? ""
            return .look(["\(prog) \(sub) \(verb)" + (target.isEmpty ? "" : " " + target)])
        }
        if sub == "search" || (sub == "auth" && verb == "status") { return .look(["\(prog) \(sub)"]) }
        return .outward("运行 " + raw)
    }
}

// MARK: - 整理会话里用过的工具

/// 整理会话里用过的一个工具，或请求过的一次权限。detail：完整命令 / 文件路径（拿得到的话）；denied：TapKite 自动拒绝了
struct DreamToolUse: Equatable {
    var kind: AgentToolKind
    var title: String
    var detail: String? = nil
    var denied = false
}

/// 一晚的预算。可调；运行说明里写出这次用了多少
struct DreamBudget: Equatable {
    /// 一晚最多核实几件事项（在跟的每天都核实，见 MatterStore.due；以前只给 6 件、只挑在等别人的）
    var maxChecks = 12
    /// 每件最多几步（一条只读的命令算一步；读文件、打开网页在 ACP 那层就放行了，靠提示语和运行说明）。
    /// 一件事要看记下的地方、再按人和话题搜一遍消息，6 步不够
    var stepsPerCheck = 8
    /// 从第一次去别处看算起，最多看多久（分钟）
    var checkMinutes = 35.0
    /// 「找过你的」那一步另给几步（查 @ 你的、私聊里等你回的）
    var inboxSteps = 12
    /// 「找过你的」最多回看几天（中间几天没整理成，下一轮从上次看到的那一刻接着看，最多这么多天）；第一次看几天
    var inboxDays = 7.0
    var inboxFirstDays = 3.0
    /// 做完一轮还缺东西（日报没交、到期的事项没核实、没看谁找过你）时最多追几句让它接着做
    var maxNudges = 2
    /// 其它项目的进展：每个可以查证的项目（摘录里最多标 AgentExcerptLimits.verify 个）另给几步、整个另给几分钟。
    /// 和事项核实共用一个计数（CheckMeter），只是总数按这一轮可以查证的项目加上去；整轮的总时长（totalMinutes）不变
    var stepsPerProject = 3
    var projectMinutes = 3.0
    /// 一晚最多收短几份写成流水账的记忆 / 太长的现状（MemoryDream.tidyTargets，超得最多的先收）
    var tidyFiles = 3
    /// 收短算不算数：收到上限以内，或者至少比原来短这么多（不然追一句；确实压不下来的可以写明原因留着）
    var tidyShrink = 0.2
    /// 候选只出现过一次、放了这么多天没再出现：日报里问一句留不留（一条只问一次）
    var staleCandidateDays = 14
    /// 一晚最多建议几条自动任务（MemoryDream.taskIdeas；多数日子一条都没有）
    var taskIdeas = 2
    /// 整轮最多多久（分钟，按墙上时间）
    var totalMinutes = 60.0
    /// 多久没有任何进展就停（分钟）：没有新的文字、工具调用、思考
    var stallMinutes = 10.0
    /// 一份报告里要细看的没办完的事最多几件（多的按记录列出，「这次没细看」）
    var reviewLimit = 10
    /// 卡片上最多摊几件要你接着办的（其余在日报里，卡上写「还有 N 件」）
    var cardLimit = 4
    /// 今天做了什么：卡片和设置页上默认摊开最要紧的几件（其余在日报里全列、页面上收起）
    var workLimit = 3

    var lookSteps: Int { maxChecks * stepsPerCheck + inboxSteps }
}

/// 只读地看别处的计数：超过步数或时间就不再放行（命令那一类；预算是给核实那一步的）
struct CheckMeter: Equatable {
    var steps = 0
    var first: Date?
    var refused = 0
    /// 这一轮有可以查证的项目：另加的步数、分钟（见 DreamBudget.stepsPerProject）
    var extraSteps = 0
    var extraMinutes = 0.0

    /// 这一轮的计数：可以查证的项目有几个，就按 DreamBudget 另加几步、几分钟
    init(projects: Int = 0, budget: DreamBudget = DreamBudget()) {
        extraSteps = max(0, projects) * budget.stepsPerProject
        extraMinutes = projects > 0 ? budget.projectMinutes : 0
    }

    /// 这一步放不放行（放行了记一步）
    mutating func admit(now: Date, budget: DreamBudget) -> Bool {
        if let f = first, now.timeIntervalSince(f) > (budget.checkMinutes + extraMinutes) * 60 { refused += 1; return false }
        guard steps < budget.lookSteps + extraSteps else { refused += 1; return false }
        if first == nil { first = now }
        steps += 1
        return true
    }
}

/// 整理会话的权限请求怎么自动答
enum DreamPolicy {
    enum Answer: Equatable {
        case allow
        case deny(String)
    }

    /// 其它 Agent 的会话记录：整理那一轮不许自己去读（其它项目的摘录由 TapKite 放进这一轮临时目录的 agents.md，只有人说的话和最后的回复）
    static let sessionStores = ["/.claude/projects", "/.codex/sessions"]
    static func touchesSessionStore(_ text: String) -> Bool { sessionStores.contains { text.contains($0) } }

    /// 末端文件可能还没创建，完整路径解析不出来时沿最近存在的上级目录核对链接。
    private static func resolvedPath(_ absolute: String) -> String? {
        var path = absolute
        var rest: [String] = []
        while true {
            if let target = realpath(path, nil) {
                defer { free(target) }
                return rest.reversed().reduce(String(cString: target)) { ($0 as NSString).appendingPathComponent($1) }
            }
            guard errno == ENOENT, path != "/", !path.isEmpty, rest.count < 64 else { return nil }
            rest.append((path as NSString).lastPathComponent)
            path = (path as NSString).deletingLastPathComponent
        }
    }

    /// ACP 的可读标题、权限摘要可能只有第一个位置。逐个核实原始请求以及同一工具较早报告的位置。
    private static func checkTargets(_ targets: ACPDreamTargets, kind: AgentToolKind, title: String, detail: String?,
                                     scope: DreamScope) -> Answer? {
        guard !targets.disallowed else { return .deny("整理不使用这个工具") }
        let references = targets.references.union([title, detail ?? ""])
        let text = references.joined(separator: "\n")
        if touchesSessionStore(text) { return .deny("其它 Agent 的会话记录不让整理自己读（摘录在 agents.md 里）") }
        if let off = scope.mentionsOffLimits(text) { return .deny(scope.offLimitsReason(off)) }

        var paths = targets.paths
        for ref in references {
            if ref.hasPrefix("file://") || ref.hasPrefix("/") || ref.hasPrefix("~") || ref.hasPrefix(".") || ref.hasPrefix("$HOME/") {
                paths.insert(ref)
            }
        }
        if kind == .read, paths.isEmpty {
            if let p = ["读取 ", "列出 "].first(where: title.hasPrefix) { paths.insert(String(title.dropFirst(p.count))) }
            else { return .deny("看不出要读哪个文件") }
        }
        if kind == .execute, let detail {
            for segment in ShellCheck.split(ShellCheck.stripHeredocs(detail)).segments {
                for word in segment.words + segment.reads + segment.writes where word.contains("/") && !word.contains("://") {
                    paths.insert(word)
                }
            }
        }
        let bases = [scope.root] + targets.directories.compactMap { scope.absolute($0, cwd: scope.root) }
        guard paths.count * bases.count <= 512 else { return .deny("这次要检查的路径过多") }
        for var path in paths {
            if path.hasPrefix("file://") {
                guard let url = URL(string: path), url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost"
                else { return .deny("不能核实这个文件位置") }
                path = url.path
            }
            if path.hasPrefix("$HOME/") { path = scope.home + path.dropFirst(5) }
            if path.hasPrefix("${HOME}/") { path = scope.home + path.dropFirst(7) }
            guard !path.contains("\0"), !path.isEmpty else { return .deny("不能核实这个文件位置") }
            for base in bases {
                guard let abs = scope.absolute(path, cwd: base), let real = resolvedPath(abs) else {
                    return .deny("不能核实这个文件位置")
                }
                for target in Set([abs, real]) {
                    if touchesSessionStore(target.lowercased()) {
                        return .deny("其它 Agent 的会话记录不让整理自己读（摘录在 agents.md 里）")
                    }
                    if let off = scope.offLimit(target) { return .deny(scope.offLimitsReason(off)) }
                    if kind == .edit, targets.paths.contains(path) || !targets.directories.contains(path),
                       !scope.isAllowed(target) { return .deny("写到允许范围外") }
                }
                if path.hasPrefix("/") || path.hasPrefix("~/") { break }
            }
        }
        return nil
    }

    static func decide(kind: AgentToolKind, title: String, detail: String?, targets: ACPDreamTargets? = nil,
                       scope: DreamScope, meter: inout CheckMeter,
                       now: Date, budget: DreamBudget) -> Answer {
        if let targets {
            if let denial = checkTargets(targets, kind: kind, title: title, detail: detail, scope: scope) { return denial }
        } else {
            let text = title + "\n" + (detail ?? "")
            if touchesSessionStore(text) { return .deny("其它 Agent 的会话记录不让整理自己读（摘录在 agents.md 里）") }
            if let off = scope.mentionsOffLimits(text) { return .deny(scope.offLimitsReason(off)) }
        }
        switch kind {
        case .read, .search, .think:
            return .allow
        case .fetch:
            // 只读的网络请求（核实时打开网页）：算一步
            return meter.admit(now: now, budget: budget) ? .allow : .deny("核实的预算用完了")
        case .edit:
            // 看不出写哪的不放（Claude 的权限请求里 detail 是文件路径）
            let raw = detail ?? (title.hasPrefix("修改 ") ? String(title.dropFirst(3)) : "")
            guard let p = scope.absolute(raw, cwd: scope.root), raw.hasPrefix("/") || raw.hasPrefix("~") else { return .deny("看不出要写哪个文件") }
            return scope.isAllowed(p) ? .allow : .deny("写到允许范围外：" + scope.pretty(p))
        case .execute:
            let cmd = detail ?? (title.hasPrefix("运行 ") ? String(title.dropFirst(3)) : title)
            switch ShellCheck.classify(cmd, scope: scope, cwd: scope.root) {
            case .local, .write: return .allow
            case .look: return meter.admit(now: now, budget: budget) ? .allow : .deny("核实的预算用完了")
            case .outward(let why): return .deny(why)
            }
        case .other:
            // 别的工具多半是 MCP（发消息、建文档……）：一律不放
            return .deny("不认识的工具：" + title)
        }
    }

    /// 按回答挑权限选项（只允许这一次：「总是允许」会在 Claude 那边写持久规则）
    static func option(_ a: Answer, options: [(id: String, name: String, kind: String)]) -> String? {
        switch a {
        case .allow:
            return options.first { $0.kind == "allow_once" }?.id
        case .deny:
            return options.first { $0.kind == "reject_once" }?.id
        }
    }
}

/// 运行说明里的三类动作（TapKite 按用过的工具自己数，不让模型报）
enum DreamActions {
    struct Summary: Equatable {
        /// 只读地看了哪些地方（~/tapkite 和允许的目录外面的；去重，按先后）
        var looks: [String] = []
        /// 可能对外 / 超出整理范围的
        var outward: [String] = []
        /// TapKite 拦下的
        var blocked: [String] = []
    }

    static func summarize(_ uses: [DreamToolUse], scope: DreamScope) -> Summary {
        func strip(_ s: String, _ prefix: String) -> String { s.hasPrefix(prefix) ? String(s.dropFirst(prefix.count)) : s }
        var s = Summary()
        func add(_ v: String, _ list: inout [String]) { if !list.contains(v) { list.append(v) } }
        // 拦下的那一条（权限请求被拒）在工具列表里也会出现一次（状态是失败）：按标题和命令认出来，不再算进别的两类
        let deniedKeys = Set(uses.filter(\.denied).map { $0.title + "\u{1}" + ($0.detail ?? "") })
        for u in uses {
            if u.denied { add(describe(u), &s.blocked); continue }
            if deniedKeys.contains(u.title + "\u{1}" + (u.detail ?? "")) { continue }
            // 读文件、搜索在 ACP 那层自动放行（拦不住）：碰了会话记录、没勾的项目的，照实写成超出范围
            if u.kind != .think {
                let text = u.title + "\n" + (u.detail ?? "")
                if DreamPolicy.touchesSessionStore(text) { add("读了其它 Agent 的会话记录：" + describe(u), &s.outward); continue }
                if let off = scope.mentionsOffLimits(text) { add("看了" + scope.offLimitsReason(off).replacingOccurrences(of: "，不看：", with: "：") , &s.outward); continue }
            }
            switch u.kind {
            case .fetch:
                add(strip(u.title, "打开 ") + "（打开网页）", &s.looks)
            case .search where u.title.hasPrefix("搜索"):       // 网上搜索；查找文件内容的标题是「查找 …」
                add(u.title, &s.looks)
            case .read:
                let raw = u.detail ?? strip(u.title, "读取 ")
                if let p = scope.absolute(raw, cwd: scope.root), raw.hasPrefix("/") || raw.hasPrefix("~"), !scope.isOwn(p) {
                    add(scope.pretty(p) + "（读文件）", &s.looks)
                }
            case .execute:
                let cmd = u.detail ?? strip(u.title, "运行 ")
                switch ShellCheck.classify(cmd, scope: scope, cwd: scope.root) {
                case .look(let places): places.forEach { add($0, &s.looks) }
                case .outward(let why): add(why, &s.outward)
                case .local, .write: break
                }
            case .edit:
                let raw = u.detail ?? strip(u.title, "修改 ")
                // 不知道改的是哪个文件（标题还是「修改文件」）就不算
                if raw.hasPrefix("/") || raw.hasPrefix("~"), let p = scope.absolute(raw, cwd: scope.root), !scope.isAllowed(p) {
                    add("修改 " + scope.pretty(p), &s.outward)
                }
            case .other where u.title.lowercased().hasPrefix("mcp"):
                add(u.title, &s.outward)
            default:
                break
            }
        }
        return s
    }

    /// 一步动作（一条命令）在日报里最多写多少字
    static let describeLimit = 200

    private static func describe(_ u: DreamToolUse) -> String {
        // 命令可能很长（整段脚本）：写到 describeLimit 字，没写完的说明后面还有多少，不留一个点不开的「…」
        let d = (u.detail ?? u.title).replacingOccurrences(of: "\n", with: " ")
        return d.count > describeLimit ? String(d.prefix(describeLimit)) + "……（后面还有 \(d.count - describeLimit) 字）" : d
    }
}

// MARK: - 看门狗（墙上时间）

/// 总时长和「多久没有任何进展」。按墙上时间算：电脑睡着时 DispatchTime 不走，睡醒以后要马上看出已经超时
struct DreamWatch: Equatable {
    var started: Date
    var lastProgress: Date

    init(started: Date) { self.started = started; lastProgress = started }

    mutating func progressed(_ now: Date) { lastProgress = now }

    /// 该停了就给原因（timeout / stalled），否则 nil
    func check(_ now: Date, budget: DreamBudget) -> String? {
        if now.timeIntervalSince(started) >= budget.totalMinutes * 60 { return "timeout" }
        if now.timeIntervalSince(lastProgress) >= budget.stallMinutes * 60 { return "stalled" }
        return nil
    }
}

// MARK: - 开始前的检查

enum DreamPreflight {
    /// 查一次：nil = 能开始；否则一句中文原因。测试里换成假的
    static var check: (RewriteAgent, @escaping (String?) -> Void) -> Void = { agent, done in
        DispatchQueue.global(qos: .utility).async {
            let why = run(agent)
            DispatchQueue.main.async { done(why) }
        }
    }

    /// 各后端要连的域名（解析得了才算网络通）。自带 ACP 的那几个不知道连哪：只看后端在不在
    static func hosts(for agent: RewriteAgent) -> [String] {
        switch agent {
        case .claude: return ["api.anthropic.com"]
        case .codex: return ["chatgpt.com", "api.openai.com"]
        default: return []
        }
    }

    static func run(_ agent: RewriteAgent) -> String? {
        guard AIAgentSelector.ready(agent) else { return "\(agent.displayName) 现在用不了（\(agent.loginHint)）" }
        let hosts = hosts(for: agent)
        guard !hosts.isEmpty else { return nil }
        return hosts.contains(where: { resolves($0, timeout: 6) }) ? nil : "网络不通（连不上 \(hosts[0])）"
    }

    /// 在限定时间里解析一个域名（getaddrinfo 断网时可能卡很久：放到别的线程，等不到就当不通）
    static func resolves(_ host: String, timeout: TimeInterval) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let lock = NSLock()
        DispatchQueue.global(qos: .utility).async {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                                 ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var res: UnsafeMutablePointer<addrinfo>?
            let r = getaddrinfo(host, "443", &hints, &res)
            if res != nil { freeaddrinfo(res) }
            lock.lock(); ok = r == 0; lock.unlock()
            sem.signal()
        }
        guard sem.wait(timeout: .now() + timeout) == .success else { return false }
        lock.lock(); defer { lock.unlock() }
        return ok
    }
}

// MARK: - 什么时候做什么

/// 一天里没做成的几次（按整理的那一天记；做成了就清掉）
struct DreamAttempts: Codable, Equatable {
    /// 哪一天（yyyy-MM-dd：那天的整理钟点之后）
    var day: String
    /// 会话开起来了、没正常结束的次数（开始前检查没过的不算，只记原因）
    var failures = 0
    /// 最近一次没做成的原因（中文一句）
    var lastError: String?
    /// 下一次最早什么时候再试
    var nextTry: Date?
    /// 当天结束都没成，已经告诉过用户
    var notified = false
    /// 这一天会话开起来了、没做成的后端（RewriteAgent.rawValue）：下一次换一个能用的试（MemoryDream.pickAgent）
    var agents: [String]? = nil
}

enum DreamSchedule {
    enum Action: Equatable {
        case wait
        case openReport(UUID)
        case notify(String)
        case run
        /// 补跑：今天的钟点是在电脑睡着 / TapKite 没开着的时候过去的（醒来、启动时已经过了钟点，今天还没整理过），不等 10 分钟空闲
        case runMissed
        /// 补跑出来、先以圆点放在右上角的那份汇报，你已经点开看过了（或者关掉了）：不用再弹
        case forgetReport
    }

    struct Inputs {
        var now: Date
        var calendar: Calendar = .current
        var enabled: Bool
        var hour: Int
        var keepHistory: Bool
        var running: Bool
        /// 用户多久没碰电脑了（秒）
        var idle: Double
        var busy: Bool
        var locked: Bool
        var lastRun: Date?
        var pendingReport: UUID?
        var attempts: DreamAttempts?
        /// 电脑最近一次醒来 / TapKite 启动的时间：晚于今天的钟点 = 钟点过去的时候电脑睡着或者 TapKite 没开，错过了
        var wokeAt: Date? = nil
        /// 哪天补跑过（开始了会话的那天；补跑每天最多一次，之后照旧等空闲）
        var catchUpDay: String? = nil
        /// 待看的汇报是补跑出来、你正用着电脑时先放在右上角的：要等你离开过一次再回来才弹
        var pendingAfterAway = false
        /// 那份汇报放上去以后，你离开过（连着 awayAfter 秒没碰电脑）
        var awaySeen = false
        /// 那份汇报你已经在右上角点开看过了，或者已经关掉了
        var reportSeen = false
    }

    /// 开始整理要空闲多久（秒）
    static let idleToStart: Double = 600
    /// 刚碰过电脑（秒）：汇报、没做成的那句都等这时候
    static let backWithin: Double = 20
    /// 补跑：醒来 / 启动以后先等这么久（网络连上、启动时那几下预热过去）再开始
    static let missedGrace: TimeInterval = 90
    /// 补跑完的时候你多久以内碰过电脑算「正在用」（汇报先放在右上角、不弹到手边）
    static let activeWithin: Double = 60
    /// 连着这么久没碰电脑算离开过（补跑出来的汇报等你下一次回来再弹）
    static let awayAfter: Double = 300
    /// 一天最多开几次会话（都没正常结束就不再试，等明天）
    static let maxFailures = 3
    /// 会话没正常结束后、开始前检查没过后，各隔多久再试
    static let retryAfterFailure: TimeInterval = 30 * 60
    static let retryAfterPreflight: TimeInterval = 15 * 60

    static func dayString(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func decide(_ i: Inputs) -> Action {
        let present = i.idle < backWithin && !i.locked && !i.busy
        // 补跑出来、你正用着电脑时先放在右上角的那份：你已经点开看过 / 关掉了就不再弹；没看的等你离开过一次、回来时再弹（不打断正在干的活）
        if i.pendingReport != nil, i.pendingAfterAway, i.reportSeen { return .forgetReport }
        // 整理完的汇报：等用户回来（刚碰过电脑、没锁屏、没有对话在跑）再打开
        if let id = i.pendingReport, present, !i.pendingAfterAway || i.awaySeen { return .openReport(id) }
        // 哪天一直没做成：那一天过去了、用户回来了，说一次
        if let a = i.attempts, !a.notified, a.lastError != nil, a.day < dayString(i.now, i.calendar), present {
            return .notify(notice(a, calendar: i.calendar))
        }
        guard i.enabled, i.keepHistory, !i.running else { return .wait }
        guard let due = i.calendar.date(bySettingHour: i.hour, minute: 0, second: 0, of: i.now), i.now >= due else { return .wait }
        if let last = i.lastRun, last >= due { return .wait }
        if let a = i.attempts, a.day == dayString(i.now, i.calendar) {
            if a.failures >= maxFailures { return .wait }
            if let n = a.nextTry, i.now < n { return .wait }
        }
        // 错过了：钟点过去的时候电脑睡着 / TapKite 没开（醒来、启动在钟点之后），今天还没补跑过 → 你回来就整理，不等 10 分钟空闲
        // （合盖过夜、早上打开一直在用，等空闲可能要等到中午，日报就没有「早上先看一眼」的意义了）。
        // 醒来先等一会儿让网络连上、预热过去；有对话在跑就等它跑完，不抢；锁着屏（还没登录进来）也等。每天最多补一次，之后照旧等空闲
        if let woke = i.wokeAt, woke > due, i.catchUpDay != dayString(i.now, i.calendar) {
            guard i.now >= woke.addingTimeInterval(missedGrace), !i.busy, !i.locked else { return .wait }
            return .runMissed
        }
        guard i.idle >= idleToStart, !i.busy else { return .wait }
        return .run
    }

    /// 一份汇报整理完怎么出现
    enum Presentation: Equatable {
        /// 等你回来（刚碰过电脑）弹到手边：开着过夜、早上回来的那种照旧
        case popWhenBack
        /// 先以圆点放在右上角（刚做完没看，琥珀），你点它、或者下一次离开再回来时才弹：补跑完的时候你正在用电脑，不打断你
        case shelfFirst
    }

    static func presentation(catchUp: Bool, idle: Double, locked: Bool) -> Presentation {
        catchUp && idle < activeWithin && !locked ? .shelfFirst : .popWhenBack
    }

    /// 日志里写清楚是哪一种触发
    static func trigger(_ a: Action, wokeAt: Date?, hour: Int, calendar: Calendar = .current) -> String {
        switch a {
        case .runMissed:
            let t = wokeAt.map { d -> String in let c = calendar.dateComponents([.hour, .minute], from: d); return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0) } ?? "刚才"
            return "错过了 \(hour) 点那次（电脑睡着或 TapKite 没开，\(t) 才醒来 / 启动），现在补上，不等空闲"
        case .run: return "\(hour) 点后第一次空闲 10 分钟，开始"
        default: return ""
        }
    }

    /// 那一天一直没做成时告诉用户的那一句：原因 + 能做什么
    static func notice(_ a: DreamAttempts, calendar: Calendar) -> String {
        let day = a.day.split(separator: "-").suffix(2).map { String(Int($0) ?? 0) }.joined(separator: "/")
        return "\(day) 的后台整理没做成（\(a.lastError ?? "原因不明")），那天的日报没出。下次空闲时会接着整理；想现在整理，到「事项与日报」右上角点「现在整理」。"
    }

    /// 会话没正常结束的原因 → 给人看的一句（不把英文报错原样给用户；原文在日志里）
    static func reason(_ why: String, budget: DreamBudget) -> String {
        let w = why.lowercased()
        switch why {
        case "timeout": return "超过 \(Int(budget.totalMinutes)) 分钟没做完，停掉了"
        case "stalled": return "\(Int(budget.stallMinutes)) 分钟没有任何进展，多半是网络断了，停掉了"
        case "cancelled": return "被停掉了"
        case "max_tokens": return "回答太长被截断了"
        case "refusal": return "Agent 拒绝了"
        case "end_turn": return "Agent 什么都没写就结束了"
        case "no_report": return "Agent 没做完就停了，日报没交回"
        default: break
        }
        if ["enotfound", "getaddrinfo", "dns", "network", "econnrefused", "econnreset", "etimedout", "socket", "offline", "unreachable", "fetch failed"]
            .contains(where: w.contains) { return "连不上网络" }
        if ["401", "403", "unauthorized", "auth", "login", "credential"].contains(where: w.contains) { return "后端没登录或登录过期了" }
        if ["429", "rate", "overloaded", "529", "quota", "limit"].contains(where: w.contains) { return "后端太忙或额度用完了" }
        if w.hasPrefix("会话没建起来") { return "Agent 没启动起来" }
        return "后端出错（详情在日志里）"
    }
}
