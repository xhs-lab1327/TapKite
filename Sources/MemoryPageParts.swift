// 记忆页的零件：时间表、按钮、列表行、右栏的节、来源一行
import SwiftUI

struct MemorySchedule: View {
    @Environment(\.dismiss) private var dismiss
    @State private var enabled: Bool
    @State private var hour: Int
    let keepHistory: Bool
    let save: (Bool, Int) -> Void

    init(dream: MemoryPageDream, save: @escaping (Bool, Int) -> Void) {
        _enabled = State(initialValue: dream.enabled.wrappedValue)
        _hour = State(initialValue: dream.hour.wrappedValue)
        keepHistory = dream.keepHistory
        self.save = save
    }

    var body: some View {
        let plan = MemoryPageDream.Schedule(enabled: enabled, keepHistory: keepHistory, hour: hour)
        VStack(alignment: .leading, spacing: 10) {
            Text("后台整理").font(DS.Workspace.section)
            HStack {
                Text("每天整理一次").font(DS.Workspace.body)
                Spacer()
                Toggle("每天整理一次", isOn: $enabled)
                    .toggleStyle(WorkspaceSwitchStyle()).labelsHidden()
                    .accessibilityLabel("每天整理一次")
            }
            Text(plan.explanation)
                .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            if enabled {
                // 记录保存关着时仍可编辑偏好，只有用户按下保存才写回。
                Picker("计划时间", selection: $hour) {
                    ForEach(0..<24, id: \.self) { h in
                        Text(String(format: "%02d:00", h)).tag(h)
                    }
                }
                .pickerStyle(.menu)
                .tint(DS.Workspace.ink)
                .accessibilityIdentifier("memory.schedule.hour")
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).tint(DS.Workspace.ink)
                Button("保存") { save(enabled, hour) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(DS.Workspace.primaryFill)
            }
            .padding(.top, 4)
        }
        .buttonStyle(.automatic)
        .foregroundStyle(DS.Workspace.ink)
        .frame(width: 290).padding(20)
    }
}

struct MemoryAction: View {
    let title: String
    let symbol: String?
    let accent: Bool
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, accent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.accent = accent
        self.action = action
    }

    var body: some View {
        if accent {
            Button(action: action) {
                Text(title).frame(maxWidth: .infinity)
            }.buttonStyle(.dsPrimary)
        } else {
            Button(action: action) {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                    Text(title)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }
                .font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
                .frame(minHeight: 35).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

struct MemoryListRow: View {
    let title: String
    let symbol: String
    let note: String
    let date: String
    let selected: Bool
    var narrow = false
    let action: () -> Void
    @State private var hovering = false

    private var noteTag: some View {
        HStack(spacing: 3) {
            if note == "缺少证据" || note == "未关联" { Image(systemName: "exclamationmark.circle") }
            Text(note)
        }
        .font(DS.Workspace.caption).fixedSize()
        .foregroundStyle(note == "草稿" || note == "已采用" ? DS.Workspace.secondary : DS.Workspace.accent)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 5))
    }

    private var dateText: some View {
        Text(date).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).monospacedDigit().fixedSize()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Workspace.rowGap) {
                Image(systemName: symbol).font(.system(size: 14))
                    .frame(width: DS.Workspace.icon).accessibilityHidden(true)
                    .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(DS.Workspace.body.weight(selected ? .semibold : .medium))
                        .tracking(0.3)
                        .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !date.isEmpty && (narrow || !note.isEmpty) {
                        HStack(spacing: 8) {
                            if narrow { dateText }
                            if !note.isEmpty { noteTag }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !note.isEmpty && date.isEmpty { noteTag }
                if !date.isEmpty && !narrow { dateText }
            }
            .padding(.vertical, 9).padding(.horizontal, DS.Workspace.rowInset)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(selected ? DS.Workspace.selection : hovering ? DS.Workspace.panel : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

/// 右栏的一节：小标题（右边可带一句）+ 内容
struct MemoryDetailSection<Content: View>: View {
    let title: String
    var trailing: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(DS.Workspace.muted)
                Spacer(minLength: DS.Space.s)
                if !trailing.isEmpty { Text(trailing).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 历史补充缺证的完整原因，首屏只保留补证或查找操作。
struct MemoryNoticeBox: View {
    let title: String
    let lines: [String]

    var body: some View {
        let tone = DS.Tone.warn
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "doc.questionmark").font(.system(size: 11, weight: .semibold))
                Text(title).font(DS.Workspace.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(tone.color)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(tone.color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(tone.color.opacity(0.22)))
    }
}

/// 来源不明的那一行：说明 + git 历史里的线索（标明是推断）
struct MemoryUnknownSource: View {
    let detail: String
    let inferred: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "questionmark.square.dashed").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Workspace.muted).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(MemoryDisplay.unknownTitle).font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text)
                Text(detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
                if let inferred {
                    Text(inferred).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
    }
}

/// 来源一行：图标 · 谁 · 写下 / 改过 · 什么时候；用户当时说的那句；后端、提交号（记录不在了的如实写）。
/// 那次对话还在就能点开；有提交号的能「撤销这一次」；分不清的几个各一行，各自能点开
struct MemorySourceRowView: View {
    let row: MemoryDisplay.SourceRow
    var onOpen: (UUID) -> Void = { _ in }
    var onUndo: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: row.symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(row.sourceNote == nil ? DS.Workspace.secondary : DS.Workspace.muted).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                // 能打开的箭头跟在时间后面：每一行的右边缘一样齐，下面的「撤销这一次」也对得齐
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(row.title).font(DS.Workspace.control)
                        .foregroundStyle(row.sourceNote == nil ? DS.Workspace.ink : DS.Workspace.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DS.Space.s)
                    Text(row.when).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
                    if row.conversation != nil {
                        Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                    }
                }
                .modifier(MemoryClickable(id: row.conversation, onOpen: onOpen, help: "打开那次对话"))
                if let ex = row.excerpt {
                    Text(ex).font(DS.Workspace.body)
                        .foregroundStyle(row.sourceNote == nil ? DS.Workspace.secondary : DS.Workspace.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                ForEach(Array(row.options.enumerated()), id: \.offset) { _, o in
                    HStack(spacing: DS.Space.xs) {
                        Text(o.text).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if o.conversation != nil {
                            Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                        } else {
                            Text("· 记录不在了").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DS.Space.xs).padding(.vertical, 1)
                    .modifier(MemoryClickable(id: o.conversation, onOpen: onOpen, help: "打开这次对话"))
                }
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    if row.sourceNote != nil || !row.meta.isEmpty {
                        Text([row.sourceNote, row.meta].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let onUndo {
                        // 和这一行的字一样小：每一行都有一个，做成按钮样式太抢眼
                        Button(action: onUndo) {
                            Label("撤销这一次", systemImage: "arrow.uturn.backward").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("只退回这一次对这条的改动（它的文件、索引行和那次一起写的证据），别的记忆不动")
                    }
                }
            }
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
    }
}

/// 能打开对话的才有悬停底色、能点
struct MemoryClickable: ViewModifier {
    let id: UUID?
    let onOpen: (UUID) -> Void
    let help: String
    @ViewBuilder func body(content: Content) -> some View {
        if let id {
            Button { onOpen(id) } label: { content.contentShape(Rectangle()) }
                .buttonStyle(.plain).dsHoverRow().help(help).accessibilityHint(help)
        } else { content }
    }
}
