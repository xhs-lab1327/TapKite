// 只操作临时样本。对话清理回调是同步替身，不会连接账户或请求实际清理。
import Foundation
extension WorkspaceChecks {
    /// 使用记录恢复用的真实胶囊。只把问题视图放进测试窗口，不启动对话后端或占用桌面。
    static func captureRecordPill(_ record: ConversationRecord, appearance: NSAppearance?, dest: URL) throws {
        let shell = AgentCardShell(appBundleID: record.originBundleID)
        defer { shell.close(animated: false) }
        let pill = shell.pill
        shell.starred = record.starred != nil      // 有记录的卡：问题右端一颗星
        pill.setQuestion(record.title, animated: false)
        let image = pill.icon.subviews.compactMap { ($0 as? NSImageView)?.image }.first
        check(image != nil && image === AgentShellStyle.appIcon("com.apple.Notes"), "问题胶囊沿用备忘录图标")
        let w = WorkspaceOffscreenWindow(contentRect: NSRect(x: -6800, y: -6800, width: 352, height: 84),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        w.animationBehavior = .none
        w.appearance = appearance
        w.backgroundColor = NSColor(srgbRed: 0.21, green: 0.27, blue: 0.36, alpha: 1)
        w.contentView?.addSubview(pill)
        pill.frame = NSRect(x: 20, y: 20, width: 312, height: 44)
        w.orderBack(nil)
        defer { w.orderOut(nil) }
        pump(0.3)
        try save(w, to: dest, name: "record-pill")
    }

    static func historyFiles() throws {
        // 记录、日报与最近对话使用同一个排他入口。这个测试不启动后端或打开全局卡片。
        let gate = ConversationOpenRequests(), a = UUID(), b = UUID()
        var requested = 0
        func route(_ id: UUID, card: Bool, running: Bool = false, connected: Bool? = nil) -> ConversationOpenRequests.Route {
            gate.route(id, hasCard: card, running: running, connected: connected) { requested += 1 }
        }
        check(route(a, card: false) == .open && gate.begin(a), "首次打开先占位")
        check(!gate.begin(a) && gate.begin(b), "只排除相同的记录 ID，另一个会话独立打开")
        check(route(a, card: true) == .reveal, "回放时另一入口复用原卡")
        check(route(a, card: false) == .wait && route(a, card: false) == .wait, "卡片在连接期间关闭，再点两次仍等原连接清理")
        gate.finish(b)
        check(requested == 0, "不同对话不能释放这次打开")
        gate.finish(a)
        gate.finish(a)
        check(requested == 1 && gate.begin(a), "迟到回调只让当前记录重开一次")
        gate.finish(a)
        check(route(a, card: true, connected: true) == .reveal, "闲置的已连接卡回到手边")
        check(route(a, card: true, running: true) == .reveal, "首次连接尚未绑定也复用")
        check(route(a, card: true, connected: false) == .open, "失效会话重新接回")
        check(route(a, card: true) == .open, "上一次启动失败后可以重开")
        let originalService = Coordinator.RecordService(revision: 4, selected: .codex, effective: .codex)
        check(originalService != Coordinator.RecordService(revision: 6, selected: .codex, effective: .codex) &&
              originalService != Coordinator.RecordService(revision: 4, selected: .codex, effective: .claude) &&
              originalService != Coordinator.RecordService(revision: 4, selected: nil, effective: .codex),
              "中途切换后切回、备用服务改变或失效均撤回排队发送")
        // 独立的隐藏外壳，不挂到全局胶囊架，不创建服务、麦克风或剪贴板请求。
        let shell = AgentCardShell(appBundleID: nil)
        shell.conversationKey = a.uuidString
        let unsent = "  待发内容  "
        shell.capsule.setText(unsent)
        shell.capsule.onTextChange?()
        func pressReturn(_ shell: AgentCardShell) {
            let field = shell.capsule.field
            if let action = field.action { field.sendAction(action, to: field.target) }
        }
        pressReturn(shell)
        shell.capsule.onMorphTap?(.send)
        check(shell.capsule.text == unsent && shell.capsule.morph.dimmed, "连接尚未建立时回车和按钮均保留完整输入")
        var sent: [String] = []
        shell.sessionReady = { false }
        shell.onFollowUp = { sent.append($0) }
        pressReturn(shell)
        shell.capsule.onMorphTap?(.send)
        check(shell.capsule.text == unsent && sent.isEmpty, "已有回调但会话已断开时不提交")
        shell.close(animated: false)
        let retry = AgentCardShell(appBundleID: nil)
        retry.conversationKey = b.uuidString
        retry.recoverInput(from: shell)
        check(retry.capsule.text.isEmpty, "其它会话不接收原卡输入")
        retry.conversationKey = a.uuidString
        retry.recoverInput(from: shell)
        check(retry.capsule.text == unsent, "同会话接回失败后重试保留草稿")
        retry.onFollowUp = { sent.append($0) }
        pressReturn(retry)
        check(retry.capsule.text.isEmpty && sent == ["待发内容"], "接通后回车发送一次并清理草稿")
        retry.capsule.setText("第二问")
        retry.capsule.onMorphTap?(.send)
        check(retry.capsule.text.isEmpty && sent == ["待发内容", "第二问"], "按钮仍可提交新文字")
        retry.close(animated: false)
        let save = Settings.shared.keepHistory
        Settings.shared.keepHistory = true
        defer { Settings.shared.keepHistory = save }
        let root = AgentMemory.root.appendingPathComponent("history-checks")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        func sub(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }
        let source = History(dir: sub("origin"))
        let noteID = "com.apple.Notes"
        let note = source.startConversation(agent: "Codex", app: "备忘录", bundleID: noteID,
                                            scene: nil, fieldText: nil, question: "请整理")!
        let voice = VoiceRecord(kind: .ai, text: "语音", app: "备忘录", bundleID: noteID, result: "已回答", ok: true)
        source.addVoice(voice)
        source.appendTurn(note, .init(role: .user, text: "继续"))
        source.setSession(note, backend: "codex", sessionId: "模拟")
        check(source.flush(), "保存带来源的会话和语音")
        // 正在跑的一段边跑边存、插话记成插话、旧记录认出插话（重新安装是直接结束进程：等不到这一轮结束再记）
        do {
            let h = History(dir: sub("staged"))
            let id = h.startConversation(agent: "Codex", app: nil, scene: nil, fieldText: nil, question: "把这几件都做了")!
            let before = h.conversation(id)!.updated
            h.stageTurn(id, .init(role: .assistant, text: "做了 2 件", tools: ["读文件"], raw: "做了 2 件\n\n```tapkite\n{}\n```"))
            h.stageTurn(id, .init(role: .assistant, text: "做了 5 件", tools: ["读文件", "写文件"], raw: "做了 5 件\n\n```tapkite\n{}\n```"))
            var c = h.conversation(id)!
            check(c.turns.count == 2 && c.turns[1].partial == true && c.turns[1].text == "做了 5 件" && c.turns[1].tools.count == 2, "边跑边存：只有一段在存的，后一次换掉前一次")
            check(c.updated == before, "边跑边存不算更新（接回会话时拿更新时间认记录有没有被别处动过）")
            check(h.flush(), "保存在存的那一段")
            let killed = History(dir: sub("staged")).conversation(id)!
            check(killed.turns.count == 2 && killed.turns[1].partial == true && killed.turns[1].raw?.contains("```tapkite") == true, "进程被直接结束：重新读出来，最后存的那一段还在（卡片的原文也在）")
            // 这一轮跑完：正式的一段换掉在存的
            h.appendTurn(id, .init(role: .assistant, text: "都做完了", tools: ["读文件", "写文件"], raw: "都做完了"))
            c = h.conversation(id)!
            check(c.turns.count == 2 && c.turns[1].partial == nil && c.turns[1].text == "都做完了", "跑完了：正式的一段换掉在存的，不留两段")
            h.stageTurn(id, .init(role: .assistant, text: "多余的"))
            check(h.conversation(id)!.turns.count == 2, "上一条不是用户的话：不存（没有在跑的一轮）")
            // 没等到跑完就被结束、重开后用户接着说：在存的那一段就此算数
            h.appendTurn(id, .init(role: .user, text: "再做一件", interject: false))
            h.stageTurn(id, .init(role: .assistant, text: "做到一半"))
            h.appendTurn(id, .init(role: .user, text: "继续", interject: true))
            c = h.conversation(id)!
            check(c.turns.map(\.role) == [.user, .assistant, .user, .assistant, .user] && c.turns[3].partial == nil && c.turns[3].text == "做到一半",
                  "在存的那一段后面来了用户的话：那一段留下、不再算在存的")
            check(c.interjectionFlags(notSaid: { _ in false }) == [false, false, false, false, true], "新记录：插话照记下的认")

            // 旧记录：没记哪几句是插话。被插话打断时回答和那句话是同一刻写的；正常的一轮回答写在结束时、下一句晚得多
            let t0 = Date(timeIntervalSince1970: 1_800_000_000)
            func turn(_ role: ConversationTurn.Role, _ text: String, _ at: TimeInterval) -> ConversationTurn {
                var t = ConversationTurn(role: role, text: text)
                t.date = t0.addingTimeInterval(at)
                return t
            }
            var old = ConversationRecord(agent: "Codex")
            old.turns = [turn(.user, "首问", 0), turn(.assistant, "答一", 600), turn(.user, "插话一", 600.2), turn(.assistant, "答二", 1200),
                         turn(.user, "插话二", 1200), turn(.assistant, "答三", 1300), turn(.user, "隔了一会儿的新问题", 1500),
                         turn(.assistant, "答四", 1600), turn(.user, "在卡片「X」上点了「好」", 1600), turn(.user, "回答没存下来之后说的", 3000)]
            let notSaid: (String) -> Bool = { $0.hasPrefix("在卡片") }
            check(old.interjectionFlags(notSaid: notSaid) == [false, false, true, false, true, false, false, false, false, false],
                  "旧记录：上一条是回答、同一刻写的、又是用户自己说的 = 插话；隔了一会儿的、点卡片按钮另开的、上一条不是回答的都不是")
            // 旧版重新打开过：卡片状态的轮次是按「每句话一轮」数的（0…5），真的只有 4 轮（0：首问 + 两句插话，1、2、3）
            old.cardStates = ["1/a": AICardStateRecord({ let s = AICardState(); s.collapsed = true; return s }()),
                              "2/a": AICardStateRecord({ let s = AICardState(); s.ended = true; return s }()),
                              "2/b": AICardStateRecord({ let s = AICardState(); s.ignored = true; return s }()),
                              "5/c": AICardStateRecord({ let s = AICardState(); s.ended = true; return s }())]
            check(old.adoptInterjections(notSaid: notSaid), "旧记录认出插话：改了")
            check(old.turns.filter { $0.role == .user }.map { $0.interject } == [false, true, true, false, false, false], "认出来的记到每一句上")
            check(Set(old.cardStates!.keys) == ["0/a", "0/b", "3/c"] && old.cardStates!["0/a"]?.ended == true,
                  "卡片状态的轮次跟着挪：插话那几轮并回第 0 轮（同一张卡后面的算数），最后一轮从 5 变成 3（\(old.cardStates!.keys.sorted())）")
            check(!old.adoptInterjections(notSaid: notSaid), "认过一次就不再改")
            // 一口气写进去的几条（时间挤在一起）：不当插话
            var burst = ConversationRecord(agent: "Codex")
            burst.turns = [turn(.user, "首问", 0), turn(.assistant, "答一", 0.01), turn(.user, "第二问", 0.02), turn(.assistant, "答二", 0.03)]
            check(burst.interjectionFlags(notSaid: notSaid) == [false, false, false, false], "回答和前面那句话也挤在同一刻（不是真的跑过一会儿）：不算插话")
            // 没被旧版重新打开过的：轮次本来就是真的（最大的不超过真的轮数），不挪
            var live = ConversationRecord(agent: "Codex")
            live.turns = [turn(.user, "首问", 0), turn(.assistant, "答一", 600), turn(.user, "插话一", 600), turn(.assistant, "答二", 1200)]
            live.cardStates = ["0/a": AICardStateRecord({ let s = AICardState(); s.ended = true; return s }())]
            check(live.adoptInterjections(notSaid: notSaid) && Set(live.cardStates!.keys) == ["0/a"], "轮次本来就对的旧记录：只记插话，不挪状态")
            // 旧文件（没有这两个字段）照样读得出来
            let legacy = #"{"role":"user","text":"旧的一句","date":0,"tools":[]}"#
            let decoded = try? JSONDecoder().decode(ConversationTurn.self, from: Data(legacy.utf8))
            check(decoded?.text == "旧的一句" && decoded?.interject == nil && decoded?.partial == nil, "旧记录里的一句（没有插话 / 在存的标记）照样读得出来")
        }
        let restoredOrigin = History(dir: sub("origin"))
        let restoredNote = restoredOrigin.conversation(note)!
        check(WorkspaceRecord.conversation(restoredNote).originBundleID == noteID &&
              WorkspaceRecord.voice(restoredOrigin.voice.first!).originBundleID == noteID, "重载和续聊保留原应用")
        let context = AppContext(app: "备忘录", bundleID: noteID)
        var old = ConversationRecord(agent: "Codex", app: context.app, scene: context.full + "\n窗口：本地")
        let legacy = try JSONDecoder().decode(ConversationRecord.self, from: JSONEncoder().encode(old))
        check(legacy.bundleID == nil && legacy.originBundleID == noteID, "旧记录只从原始场景首行恢复图标")
        old.bundleID = "com.apple.Preview"
        check(old.originBundleID == old.bundleID, "保存的应用标识优先于文本")
        old.bundleID = nil
        for invalid in ["应用：备忘录", "窗口：网页\n" + context.full, "应用：别的应用（com.apple.Notes）", "应用：备忘录（/tmp/ABC）"] {
            old.scene = invalid
            check(old.originBundleID == nil, "不从名称、引用文本或错误标识猜测来源")
        }
        let dir = sub("normal")
        let h = History(dir: dir)
        var forgotten = 0
        h.onForgetSession = { _, _ in forgotten += 1 }
        func newConversation(_ history: History) -> UUID {
            let id = history.startConversation(agent: "Codex", app: "练习", scene: nil, fieldText: nil, question: "演示甲")!
            history.setSession(id, backend: "codex", sessionId: "仅作测试")
            return id
        }
        let first = newConversation(h)
        h.appendTurn(first, .init(role: .assistant, text: "离线演示"))
        check(h.deleteConversation(first), "等待写入后再删除")
        check(h.conversation(first) == nil && forgotten == 1, "本机成功后调用一次清理")
        h.appendTurn(first, .init(role: .assistant, text: "迟到"))
        h.setSession(first, backend: "codex", sessionId: "迟到")
        check(h.flush() && History(dir: dir).conversation(first) == nil, "晚到回调不会复写已删对话")
        check(h.deleteConversation(first) && forgotten == 1, "重复删除幂等")
        func fallback(_ history: History, _ id: UUID) -> ConversationLog {
            let log = ConversationLog(id: id, history: history)
            log.prepareReplacement(history.sessionVersion(id)!, backend: "claude", sessionId: "备用",
                                   transcript: history.conversation(id)!.transcript)
            return log
        }
        let open = newConversation(h)
        let staged = fallback(h, open)
        check(staged.observeReplacement(.message("尚无请求")) == nil && staged.observeReplacement(.turnEnded(stopReason: "end_turn")) == nil,
              "备用会话空闲时收到事件不改绑定")
        check(h.flush() && History(dir: dir).conversation(open)?.sessionId == "仅作测试", "仅打开就退出仍能重试原会话")
        check(staged.accepts(h.conversation(open)!, backend: "claude", sessionId: "备用") &&
              !staged.accepts(h.conversation(open)!, backend: "claude", sessionId: "其它"), "只能交给当前备用会话")
        staged.user("第一问")
        check(staged.outgoing("第一问").contains("演示甲"), "首次追问附上原记录")
        check(staged.observeReplacement(.thought("思考")) == nil && staged.observeReplacement(.message(" \n")) == nil &&
              staged.observeReplacement(.error("未发出")) == nil && staged.observeReplacement(.message("过期")) == nil &&
              h.conversation(open)?.sessionId == "仅作测试", "等待、失败及失败后的迟到事件均不占用原绑定")
        staged.user("第二问")
        check(staged.outgoing("第二问").contains("演示甲") && staged.observeReplacement(.turnEnded(stopReason: "cancelled")) == nil &&
              h.conversation(open)?.sessionId == "仅作测试", "失败后重试仍带上前情，用户取消不改绑定")
        staged.user("第三问")
        check(staged.outgoing("第三问").contains("演示甲") && h.conversation(open)?.sessionId == "仅作测试", "交给发送队列仍不改绑定")
        let states = ["0/demo": AICardStateRecord(AICardState())]
        h.setCardStates(open, states)
        check(staged.observeReplacement(.message("收到了")) == true && staged.observeReplacement(.message("收到了。")) == nil,
              "收到第一段正文后只回写一次")
        let rebound = History(dir: dir).conversation(open)
        check(rebound?.backend == "claude" && rebound?.sessionId == "备用" && rebound?.cardStates == states &&
              staged.outgoing("下一问") == "下一问", "续接已落盘并保留等待时的卡片状态，后续不再附前情")
        let tappedID = newConversation(h), tapped = fallback(h, tappedID)
        check(tapped.outgoingHidden("同意").contains("演示甲") && tapped.observeReplacement(.turnEnded(stopReason: "end_turn")) == true,
              "第一步是卡片操作时同样附上前情，正常结束后绑定")
        let editedID = newConversation(h)
        h.appendTurn(editedID, .init(role: .user, text: "要改的那句"))
        let edited = fallback(h, editedID)
        let replacementText = edited.rewind(toUser: 1, with: "改写", replacing: "要改的那句")
        check(replacementText.contains("演示甲") && !replacementText.contains("要改的那句") &&
              edited.observeReplacement(.message("已改")) == true, "修改旧问题后仅使用保留的前情")
        let changedID = newConversation(h), changedEarly = fallback(h, changedID)
        changedEarly.user("原追问")
        _ = changedEarly.outgoing("原追问")
        let restarted = changedEarly.rewind(toUser: 1, with: "新追问", replacing: "原追问")
        check(restarted.contains("演示甲") && !restarted.contains("原追问") && changedEarly.observeReplacement(.message("新回复")) == true,
              "备用会话接续的第一句在回复前修改，重发带有效前情并以重发版本绑定")
        let deletedID = newConversation(h), deleted = fallback(h, deletedID)
        _ = deleted.outgoingHidden("已接通")
        check(h.deleteConversation(deletedID) && deleted.observeReplacement(.message("晚到")) == false &&
              deleted.bindingConflict && History(dir: dir).conversation(deletedID) == nil, "等待新会话回复期间删除对话，晚到回复不会复活记录")
        let movedID = newConversation(h), moved = fallback(h, movedID)
        _ = moved.outgoingHidden("接回")
        h.setSession(movedID, backend: "codex", sessionId: "已经换过")
        h.setSession(movedID, backend: "codex", sessionId: "仅作测试")
        check(!moved.accepts(h.conversation(movedID)!, backend: "claude", sessionId: "备用") &&
              moved.observeReplacement(.message("晚到")) == false && h.conversation(movedID)?.sessionId == "仅作测试",
              "绑定换走后再换回也不能接受旧回调")
        let updatedID = newConversation(h), updated = fallback(h, updatedID)
        _ = updated.outgoingHidden("正在接回")
        h.appendTurn(updatedID, .init(role: .assistant, text: "新进度"))
        check(updated.observeReplacement(.message("较早的进度")) == false && h.conversation(updatedID)?.turns.last?.text == "新进度" &&
              h.conversation(updatedID)?.sessionId == "仅作测试", "等待期间记录有新内容，旧回调不可覆盖")
        let one = VoiceRecord(date: now, kind: .dictation, text: "第一条", result: "已输入", ok: true)
        let two = VoiceRecord(date: now, kind: .dictation, text: "第二条", result: "未填入", ok: false)
        h.addVoice(one); h.addVoice(two)
        check(h.deleteVoice([one.id]), "去抖前删除并合并保留项")
        check(History(dir: dir).voice.map(\.id) == [two.id], "删除后立即重启保留正确")
        check(h.clearVoice() && History(dir: dir).voice.isEmpty, "连续删除使用更新的摘要和 inode")
        h.addVoice(one); h.addVoice(two)
        check(h.flush() && History(dir: dir).voice.count == 2, "退出前写入未满 1.5 秒的语音")
        check(h.deleteVoice([two.id]) && History(dir: dir).voice.map(\.id) == [one.id], "定时批次取消")
        let active = newConversation(h)
        check(h.flush() && History(dir: dir).conversation(active) != nil, "同一路径可重开对话")
        let linkTarget = root.appendingPathComponent("unrelated.json")
        try Data("其它数据".utf8).write(to: linkTarget)
        for scenario in ["new-inode", "modified", "symlink", "hardlink", "folder", "missing", "parent", "root"] {
            let dir = sub(scenario), test = History(dir: sub(scenario))
            var cleanupRequested = false
            test.onForgetSession = { _, _ in cleanupRequested = true }
            let id = newConversation(test)
            check(test.flush(), "模拟写入 \(scenario)")
            let reconnecting = fallback(test, id)
            _ = reconnecting.outgoingHidden("接回")
            let url = test.recordURL(id)!
            let bytes = try Data(contentsOf: url)
            switch scenario {
            case "new-inode":
                try bytes.write(to: url, options: .atomic)
            case "modified":
                let timestamp = try fm.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
                let edit = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "演示甲", with: "演示乙")
                try Data(edit.utf8).write(to: url)
                try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: url.path)
            case "parent", "root":
                let folder = scenario == "parent" ? url.deletingLastPathComponent() : dir
                let moved = sub("moved-" + scenario)
                try fm.moveItem(at: folder, to: moved)
                try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
            default:
                try fm.removeItem(at: url)
                if scenario == "folder" {
                    try fm.createDirectory(at: url, withIntermediateDirectories: true)
                    try bytes.write(to: url.appendingPathComponent("must-remain"))
                }
                if scenario == "symlink" { try fm.createSymbolicLink(at: url, withDestinationURL: linkTarget) }
                if scenario == "hardlink" { try fm.linkItem(at: linkTarget, to: url) }
            }
            check(test.recordURL(id) == nil, "来源文件失效不再提供路径")
            check(reconnecting.observeReplacement(.message("晚到")) == false && test.conversation(id)?.sessionId == "仅作测试",
                  "接回时验证磁盘版本，失败不可更新内存绑定 \(scenario)")
            if scenario == "root" || scenario == "parent" { check(test.conversationsDir == nil, "目录链接不交给 AI") }
            check(!test.deleteConversation(id), "删除前校验 \(scenario)")
            check(test.conversation(id) != nil && test.storageIssue != nil && !cleanupRequested, "冲突提示且保持会话 \(scenario)")
            if scenario != "missing" { check(fm.fileExists(atPath: url.path), "保留原地条目 \(scenario)") }
            if scenario == "folder" { check(fm.fileExists(atPath: url.appendingPathComponent("must-remain").path), "绝不递归删除") }
            let other = try Data(contentsOf: linkTarget)
            check(other == Data("其它数据".utf8), "不动外部文件 \(scenario)")
        }
        let lower = sub("lower-case")
        let original = History(dir: lower)
        let lowerID = newConversation(original)
        check(original.flush(), "保存小写文件样本")
        let originalURL = original.recordURL(lowerID)!
        let lowerURL = originalURL.deletingLastPathComponent().appendingPathComponent(lowerID.uuidString.lowercased() + ".json")
        try fm.moveItem(at: originalURL, to: lowerURL)
        let restored = History(dir: lower)
        check(restored.recordURL(lowerID)?.lastPathComponent == lowerURL.lastPathComponent, "小写归档恢复后按原文件名核验")
        restored.appendTurn(lowerID, .init(role: .assistant, text: "续接成功"))
        check(restored.flush() && History(dir: lower).conversation(lowerID)?.turns.last?.text == "续接成功", "小写归档原位保存")
        check(restored.deleteConversation(lowerID) && !fm.fileExists(atPath: lowerURL.path), "小写归档删除")
        let conflict = sub("voice-conflict")
        let changed = History(dir: conflict, primary: true)
        changed.addVoice(two)
        check(changed.flush(), "先保存本机语音")
        let url = conflict.appendingPathComponent("voice.json")
        let replacement = Data("外部修改".utf8)
        try replacement.write(to: url, options: .atomic)
        check(!changed.clearVoice() && changed.voice.count == 1 && changed.storageIssue != nil, "外部替换后不清空")
        changed.addVoice(one)
        check(!changed.flush(), "覆盖冲突如实报告")
        pump(0.04)
        let reboot = History(dir: conflict, primary: true)
        check(reboot.storageIssue?.contains("上次退出") == true, "重启后可见失败")
        reboot.dismissStorageIssue()
        check(History(dir: conflict, primary: true).storageIssue == nil, "用户已知悉")
        let retained = try Data(contentsOf: url)
        check(retained == replacement, "失败不改原文")
        let state = WorkspaceRecordsState()
        state.open(.all, day: now)
        state.filterBy(VoiceRecord.Kind.command)
        check(state.filter.kind == .voice && state.filter.type == .command && state.filter.source == nil && state.filter.day == now, "全部细分后仅指令保留日期")
        state.filterBy(BackgroundRecordSource.report)
        check(state.filter.kind == .voice && state.filter.source == nil, "语音标签不会混入对话条件")
        state.switchKind(.all)
        state.filterBy(BackgroundRecordSource.task)
        state.filterBy(VoiceRecord.Kind.dictation)
        check(state.filter.kind == .background && state.filter.type == nil && state.filter.source == .task, "对话来源独占")
        state.filter.source = nil
        check(state.filter.kind == .background && state.filter.day == now, "清除子项保留标签和日期")
        var noText = two
        noText.text = " \n"
        check(WorkspaceRecord.voice(one).recoverableText == nil && WorkspaceRecord.voice(noText).recoverableText == nil,
              "不展示空复制与成功状态的救回按钮")
        check(WorkspaceRecord.voice(two).recoverableText == two.text, "未填入保留原文")
        pump(1.55)
        let final = History(dir: dir)
        check(final.voice.map(\.id) == [one.id] && final.conversation(first) == nil, "跨越延迟写入窗口不复活")
        let leftovers = (fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".tmp") }
        check(leftovers.isEmpty, "没有遗留本次临时文件")
    }
}

extension WorkspaceChecks {
    /// 星标与接着问的 AI 手势：只用临时目录和内存里的样本，不打开卡片或后端。
    static func starsAndFollowUps() throws {
        func recs(_ n: Int) -> [ConversationRecord] { (0..<n).map { _ in ConversationRecord(agent: "a", app: "备忘录", scene: nil, fieldText: nil) } }
        var many = recs(302)
        many[301].starred = now
        check(History.evictions(many) == [many[300].id], "星标不被容量上限清理，也不占普通对话的名额")
        var kept = recs(2)
        kept[0].app = "TapKite 后台整理"
        kept[0].starred = now
        check(History.evictions(kept, max: 0, maxKept: 0) == [kept[1].id], "整理记录标了星同样保留")

        let dir = AgentMemory.root.appendingPathComponent("history-stars-\(UUID().uuidString)", isDirectory: true)
        let h = History(dir: dir)
        let first = h.startConversation(agent: "Codex", app: "备忘录", scene: nil, fieldText: nil, question: "整理评审纪要")!
        let second = h.startConversation(agent: "Codex", app: "预览", scene: nil, fieldText: nil, question: "核对配色")!
        check(h.setStarred(first, true) && h.conversations.map(\.id) == [second, first], "标星不改排序")
        check(h.starred.map(\.id) == [first] && h.setStarred(first, true), "重复标星幂等")
        check(!h.setStarred(UUID(), true), "记录不在了不能标星")
        check(h.flush() && History(dir: dir).conversation(first)?.starred != nil, "星标随记录保存")
        check(h.setStarred(first, false) && h.starred.isEmpty && h.flush() && History(dir: dir).starred.isEmpty, "取消星标也保存")

        let follow = VoiceRecord(kind: .ai, text: "顺便看看这一段", app: "预览", result: "接着问已有的对话", ok: true,
                                 conversation: second, scene: "应用：预览\n窗口：配色.png", fieldText: "原输入框")
        let other = VoiceRecord(kind: .dictation, text: "别的语音", result: "已输入", ok: true)
        h.addVoice(follow)
        h.addVoice(other)
        check(h.followUps(of: second).map(\.id) == [follow.id], "接着问的手势连着对话")
        let row = WorkspaceRecord.voice(follow)
        check(row.matches("配色.png") && row.matches("原输入框"), "记录页能按接着问时的场景搜到")
        check(h.deleteConversation(second) && h.followUps(of: second).isEmpty && h.voice.map(\.id) == [other.id],
              "删除对话连带删除接进它的手势记录，别的语音不动")
        check(h.flush() && History(dir: dir).voice.map(\.id) == [other.id], "连带删除已保存")

        // 旧版每次交给 Agent 都另记一条 AI 手势：和首问重复的清掉，接着问的连上对话，其余不动
        let t = before(0, minutes: 30)
        var old = ConversationRecord(started: t, updated: t.addingTimeInterval(60), agent: "Codex", app: "备忘录", scene: "应用：备忘录", fieldText: nil)
        old.turns = [.init(role: .user, text: "帮我看看这份清单", date: t.addingTimeInterval(1)),
                     .init(role: .assistant, text: "看过了", date: t.addingTimeInterval(8)),
                     .init(role: .user, text: "再对一下第二页", date: t.addingTimeInterval(62))]
        let dup = VoiceRecord(date: t, kind: .ai, text: "帮我看看这份清单", app: "备忘录", result: "交给 Codex 回答", ok: true)
        let spoken = VoiceRecord(date: t, kind: .ai, text: "新开一个，帮我看看这份清单", app: "备忘录", result: "交给 Codex 回答", ok: true)
        let later = VoiceRecord(date: t.addingTimeInterval(60), kind: .ai, text: "再对一下第二页", app: "预览", result: "交给 Codex 回答", ok: true)
        let rewrite = VoiceRecord(date: t, kind: .ai, text: "帮我看看这份清单", result: "已改写", ok: true)
        let stale = VoiceRecord(date: t.addingTimeInterval(-3600), kind: .ai, text: "帮我看看这份清单", result: "交给 Codex 回答", ok: true)
        let cleanup = History.aiGestureCleanup([dup, spoken, later, rewrite, stale], [old])
        check(cleanup.drop == [dup.id, spoken.id], "与首问重复的手势记录清掉（含去掉「新开一个」前的原话）")
        check(cleanup.links == [later.id: old.id], "接着问的连上那份对话")
        let source = AgentMemory.root.appendingPathComponent("history-cleanup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: source.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(old).write(to: source.appendingPathComponent("conversations/\(old.id.uuidString).json"))
        try encoder.encode([dup, later, rewrite]).write(to: source.appendingPathComponent("voice.json"))
        let loaded = History(dir: source)
        check(loaded.voice.map(\.id) == [later.id, rewrite.id] && loaded.voice.first?.conversation == old.id, "载入时整理旧的重复记录")
        check(loaded.flush() && History(dir: source).voice.map(\.id) == [later.id, rewrite.id] &&
              History(dir: source).voice.first?.conversation == old.id, "整理结果已保存，再次载入不变")

        // 记录页的「星标」：只列标了星的对话，不混语音
        var starred = old
        starred.id = UUID()
        starred.starred = now
        let rows = WorkspaceRecord.rows(conversations: [old, starred], voice: [follow], filter: RecordFilter(kind: .starred))
        check(rows.map(\.id) == [.conversation(starred.id)], "星标筛选只列标星对话")
        check(WorkspaceDigest.recentLimit(starred: 0) == 4 && WorkspaceDigest.recentLimit(starred: 1) == 3 &&
              WorkspaceDigest.recentLimit(starred: 6) == 2, "概览星标让出最近对话的行数")

        // 问题胶囊右端的星：没有记录不显示；点了把要改成的样子交给调用方；按在星上的点按不归胶囊
        let shell = AgentCardShell(appBundleID: nil)
        defer { shell.close(animated: false) }
        let pill = shell.pill
        check(pill.star.isHidden, "没有对话记录不显示星")
        var asked: Bool?
        shell.onStar = { asked = $0 }
        shell.starred = false
        check(!pill.star.isHidden && !pill.star.isOn, "有记录显示空心星")
        pill.star.onTap?()
        check(asked == true, "点空心星要求标星")
        shell.starred = true
        pill.star.onTap?()
        check(pill.star.isOn && asked == false, "点实心星要求取消")
        let w = WorkspaceOffscreenWindow(contentRect: NSRect(x: -6800, y: -6800, width: 352, height: 84),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        w.animationBehavior = .none
        w.contentView?.addSubview(pill)
        pill.frame = NSRect(x: 20, y: 20, width: 312, height: 44)
        pill.layoutSubtreeIfNeeded()
        pill.layoutContent()
        func press(_ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let onStar = press(pill.star.convert(NSPoint(x: pill.star.bounds.midX, y: pill.star.bounds.midY), to: nil))
        let onText = press(pill.convert(NSPoint(x: 80, y: 22), to: nil))
        let gate = pill.gestureGate
        check(!gate.gestureRecognizer(NSClickGestureRecognizer(), shouldAttemptToRecognizeWith: onStar) &&
              gate.gestureRecognizer(NSClickGestureRecognizer(), shouldAttemptToRecognizeWith: onText), "按在星上不展开问题，按在问题上照旧")
        check(pill.star.frame.maxX <= pill.contentView.bounds.maxX && pill.star.frame.minX > pill.contentView.bounds.midX, "星在胶囊右端")
        shell.starred = nil
        check(pill.star.isHidden, "记录删掉后不显示星")
        pill.removeFromSuperview()
    }
}
