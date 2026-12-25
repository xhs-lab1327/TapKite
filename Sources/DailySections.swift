import SwiftUI

// 日报、周报、事项的共同排版。标题栏和列表只控制导航，正文从当前归档取值。
struct DailyRule: View {
    var body: some View { Rectangle().fill(DS.Workspace.line).frame(height: 1) }
}

extension View {
    func dailyBorder() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DS.Workspace.line).allowsHitTesting(false))
    }
}

struct DailyChevron: View {
    let open: Bool
    var body: some View {
        Image(systemName: open ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(open ? DS.Workspace.accent : DS.Workspace.muted)
            .accessibilityHidden(true)
    }
}

struct DailyActionLink: View {
    let title: String
    var color: Color = DS.Workspace.accent
    var arrow = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if arrow { Image(systemName: "chevron.right").font(.system(size: 10)) }
            }
            .font(DS.Workspace.control).foregroundStyle(color)
            .frame(minHeight: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 工作

struct DailyWorkSection: View {
    let groups: [DailyDisplay.WorkGroup]
    @Binding var open: Set<Int>
    var later: Set<Int> = []
    var onChat: (UUID) -> Void
    var onMatter: (String) -> Void
    var onTodo: (Int) -> Void
    var reveal: (Int) -> Void

    static func anchor(_ index: Int) -> String { "report-work-\(index)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { DailyRule() }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: group.matter == nil ? "tray" : "list.bullet.rectangle")
                            .font(DS.Workspace.caption).frame(width: 16)
                        Text(group.title).font(DS.Workspace.control.weight(.semibold))
                            .foregroundStyle(DS.Workspace.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let tag = group.tag { Text(tag).font(DS.Workspace.caption).fixedSize() }
                        Spacer(minLength: 0)
                        if let id = group.matter, group.tag != nil {
                            DailyActionLink(title: "看这件", color: DS.Workspace.secondary) { onMatter(id) }
                                .fixedSize().accessibilityLabel("看事项，" + group.title)
                        }
                    }
                    .foregroundStyle(DS.Workspace.muted).frame(minHeight: 26)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(group.rows) { work($0).id(Self.anchor($0.id)) }
                    }
                }
                .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 16).dailyBorder()
    }

    private func work(_ row: DailyDisplay.WorkRow) -> some View {
        let expanded = open.contains(row.id)
        let earlier = row.todo.map(later.contains) ?? false
        func toggle() {
            if expanded { open.remove(row.id) }
            else { open.insert(row.id); reveal(row.id) }
        }
        return VStack(alignment: .leading, spacing: 2) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    DailyChevron(open: expanded).frame(width: 14)
                    Text(row.title).font(DS.Workspace.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if row.todo != nil {
                        Text(earlier ? "当时未完" : "还没完").font(DS.Workspace.caption)
                            .foregroundStyle(earlier ? DS.Workspace.muted : DS.Workspace.accent).fixedSize()
                    }
                    Spacer(minLength: 0)
                    if let day = row.day {
                        Text(day).font(DS.Workspace.caption.monospacedDigit())
                            .foregroundStyle(DS.Workspace.muted).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(DailyRowStyle(radius: 5))
            .accessibilityValue(expanded ? "已展开" : "已收起")

            VStack(alignment: .leading, spacing: 3) {
                if expanded {
                    // 还原报告里的原始顺序。只展示存在的字段，不为旧文档补写推断。
                    let facts = row.summary + row.detail
                    ForEach(DreamWorkStory.labels, id: \.self) { label in
                        if let match = facts.first(where: { $0.label == label }) {
                            fact(match, expanded: true).textSelection(.enabled)
                        }
                    }
                    ForEach(Array(row.conversations.enumerated()), id: \.offset) { _, c in
                        source(c).padding(.top, 5)
                    }
                    if let number = row.todo {
                        DailyActionLink(title: "查看第 \(number) 件待办", arrow: false) { onTodo(number) }
                    }
                } else {
                    Button(action: toggle) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(row.summary.enumerated()), id: \.offset) { _, line in
                                fact(line, expanded: false)
                            }
                        }
                        .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityHint("展开查看起因与来源")
                }
            }
            .padding(.leading, 21).padding(.bottom, 3)
        }
    }

    private func fact(_ line: DailyDisplay.KeyLine, expanded: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(line.label).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                .frame(width: 80, alignment: .leading)
            Text(line.text).font(DS.Workspace.control.weight(.regular)).foregroundStyle(DS.Workspace.secondary)
                .lineLimit(expanded ? nil : 2).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 21)
    }

    private func source(_ c: DailyDisplay.WorkConv) -> some View {
        let label = DailyReportText.stamp(c.label)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "bubble.left").font(DS.Workspace.caption)
            Text(label).font(DS.Workspace.control.weight(.regular))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            if c.exists {
                DailyActionLink(title: "打开原对话") { onChat(c.id) }
                    .fixedSize().accessibilityLabel("打开原对话，" + label)
                    .help("只打开这次对话")
            } else {
                Text("原对话已删除").font(DS.Workspace.caption).fixedSize()
            }
        }
        .foregroundStyle(DS.Workspace.secondary)
    }
}

// MARK: - 办完了

struct DailyDoneSection: View {
    let items: [DreamDone]
    let matters: [Matter]
    let exists: (UUID) -> Bool
    let onMatter: (String) -> Void
    let onChat: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { DailyRule() }
                let matter = item.matter.flatMap { id in matters.first { $0.id == id } }
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "checkmark.circle").foregroundStyle(DailyPalette.check)
                        .font(.system(size: 16)).frame(width: 17, height: 23)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.title).font(DS.Workspace.body.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            if let matter, item.kind == .matter, matter.status != .done {
                                Text("目前" + matter.status.label).font(DS.Workspace.caption)
                                    .foregroundStyle(DS.Workspace.muted).fixedSize()
                            }
                        }
                        .frame(minHeight: 23)
                        Text((item.kind == .notTodo ? "不用接着办 · " : "") + item.evidence)
                            .font(DS.Workspace.control.weight(.regular)).lineSpacing(3)
                            .foregroundStyle(DS.Workspace.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 21)
                    }
                    Spacer(minLength: 0)
                    if let ref = item.ref {
                        if exists(ref) {
                            DailyActionLink(title: "原对话") { onChat(ref) }
                                .fixedSize().accessibilityLabel("原对话，" + item.title)
                        } else {
                            Text("原对话已删除").font(DS.Workspace.caption)
                                .foregroundStyle(DS.Workspace.muted).fixedSize()
                        }
                    } else if let matter, item.kind == .matter {
                        DailyActionLink(title: "看事项") { onMatter(matter.id) }
                            .fixedSize().accessibilityLabel("看事项，" + item.title)
                    }
                }
                .padding(.vertical, 11)
            }
        }
        .frame(minHeight: 70)
        .padding(.horizontal, 16).dailyBorder()
    }
}

// MARK: - 周报与原文的对应关系

enum DailyReportText {
    static func stamp(_ raw: String) -> String {
        guard let match = raw.firstMatch(of: #/^(\d{2})-(\d{2}) /#), let month = Int(match.1), let day = Int(match.2) else { return raw }
        return "\(month)月\(day)日 " + raw[match.range.upperBound...]
    }

    static func field(_ key: String, in lines: [String]) -> String? {
        let prefix = "- \(key)："
        guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let value = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    struct Entry: Equatable {
        var title: String
        var summary: String
        var target: DailySelection?
    }

    /// 摘要只提取生成器已经写好的「现在」与等待原因。无法精确识别的旧格式仍按完整原文显示。
    static func weekLead(_ keys: [DailyDisplay.KeyLine], stuck: DailyDisplay.DocSection?) -> [DailyDisplay.KeyLine] {
        let reasons = stuck?.items.map(\.title) ?? []
        return keys.map { key in
            var value = key
            if key.label == DreamReportLayout.Key.moved,
               let match = key.text.firstMatch(of: #/^「([^」]+)」周初「[^」]*」→ 现在「(.+)」$/#) {
                value.text = "\(match.1) · \(match.2)"
            } else if key.label == DreamReportLayout.Key.stuck, !reasons.isEmpty {
                value.text = reasons.joined(separator: "、")
            }
            return value
        }
    }

    static func weekMatters(_ section: DailyDisplay.DocSection?, lead: [DailyDisplay.KeyLine] = []) -> [Entry] {
        guard let section, section.layout == DreamReportLayout.weekMatters else { return [] }
        return section.items.map { item in
            let refs = field(DreamReportLayout.convField, in: item.lines)
            var target: DailySelection?
            if let match = refs?.firstMatch(of: #/（matters\/([a-z0-9-]+)\.md · \[接着聊这件\]\((tapkite:\/\/matter-chat\/[a-z0-9-]+)\)）$/#),
               let id = AICardProtocol.matterChatID(fromLink: String(match.2)), id == String(match.1) {
                target = .matter(id)
            }
            let outcome = field(DreamWorkStory.result, in: item.lines)
            let summary: String
            if let outcome, lead.contains(where: { $0.text == "「\(item.title)」" + outcome }),
               let next = field("下一步", in: item.lines) {
                summary = "下一步 · " + next
            } else if let current = outcome?.firstMatch(of: #/^(?:周初「[^」]*」→ |这一周才记下这件，)现在「(.+)」$/#) {
                // 周初到现在的对照已在顶部或原文中。事项行直接展示存档的现状，不拼接今天的数据。
                summary = String(current.1)
            } else {
                summary = outcome ?? field(DreamWorkStory.did, in: item.lines) ?? field(DreamWorkStory.why, in: item.lines) ?? ""
            }
            return Entry(title: item.title, summary: summary, target: target)
        }
    }

    static func weekDailies(_ section: DailyDisplay.DocSection?) -> [Entry] {
        guard let section, section.layout == DreamReportLayout.weekDailies else { return [] }
        return section.items.compactMap { item in
            guard let m = item.title.firstMatch(of: #/^(\S+) (.*)（daily\/([0-9-]+)\.md）$/#),
                  DailyDisplay.validReport(.daily, String(m.3)) else { return nil }
            return Entry(title: String(m.1), summary: String(m.2), target: .report(.daily, String(m.3)))
        }
    }
}

struct DailyWeeklyRows: View {
    let rows: [DailyReportText.Entry]
    let matters: [Matter]
    let onSelect: (DailySelection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let target = row.target.flatMap { route -> DailySelection? in
                    if case .matter(let id) = route, !matters.contains(where: { $0.id == id }) { return nil }
                    return route
                }
                Button { if let target { onSelect(target) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.title).font(DS.Workspace.body.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 149, alignment: .leading)
                        Text(row.summary).font(DS.Workspace.control.weight(.regular))
                            .foregroundStyle(DS.Workspace.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if target != nil { DailyChevron(open: false).frame(width: 14) }
                    }
                    .multilineTextAlignment(.leading).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(DailyRowStyle(radius: 6)).disabled(target == nil)
                DailyRule()
            }
        }
    }
}
