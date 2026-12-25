// Workspace.swift — 主窗口的导航。全局语音服务、记忆与历史仍由原有对象管理。
import SwiftUI
import AppKit
import Carbon
import AVFoundation
import Speech

extension Notification.Name {
    static let workspaceHidden = Notification.Name("tapkite.workspace.hidden")
}

enum WorkspaceAppearance: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    private static let key = "workspaceAppearance"
    static var saved: Self { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }
    func apply(save: Bool) {
        if save { UserDefaults.standard.set(rawValue, forKey: Self.key) }
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// 菜单栏工具的启动来源不能由「登录时启动」偏好反推。启用登录项后手动打开仍然要有窗口。
enum WorkspaceLaunch {
    enum Destination: Equatable { case background, introduction, overview }

    /// 旧版也使用这个布尔标记。缺失、意外字符串和普通数字都不能放行首次后台整理。
    static func completedGuide(_ defaults: UserDefaults = .standard) -> Bool {
        guard let value = defaults.object(forKey: "onboarded") as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    static func permitsAutomaticReport(_ defaults: UserDefaults = .standard) -> Bool {
        completedGuide(defaults) && defaults.bool(forKey: "dreamEnabled") && defaults.bool(forKey: "keepHistory")
    }

    /// 只在升级后第一次启动判定。跳过或完成引导都不等于允许之后在后台下载。
    static func managesServiceSetup(_ defaults: UserDefaults = .standard) -> Bool {
        let key = "workspaceExplicitServiceSetup"
        let completed = completedGuide(defaults)
        if completed, let managed = defaults.object(forKey: key) as? Bool { return managed }
        let managed = !completed
        defaults.set(managed, forKey: key)
        return managed
    }

    static func isBackground(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == kAEOpenApplication else { return false }
        let source = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        return [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem].contains { key in
            source == key || event.paramDescriptor(forKeyword: key)?.booleanValue == true
        }
    }

    static func destination(background: Bool, onboarded: Bool) -> Destination {
        if background { return .background }
        return onboarded ? .overview : .introduction
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case overview, daily, memory, records, tasks, guide
    case touch, typing, ai, permissions, general, projects

    var id: Self { self }
    static let primary: [Self] = [.overview, .daily, .memory, .records, .tasks]
    static let preferences: [Self] = [.touch, .typing, .ai, .permissions, .general]
    var isPreference: Bool { self == .projects || Self.preferences.contains(self) }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .daily: return "事项与日报"
        case .memory: return "记忆"
        case .records: return "记录"
        case .tasks: return "自动任务"
        case .guide: return "手势指南"
        case .general: return "通用"
        case .permissions: return "权限"
        case .touch: return "长按手势"
        case .typing: return "语音输入"
        case .ai: return "AI 助手"
        case .projects: return DailyProjectsDisplay.title
        }
    }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .daily: return "doc.text"
        case .memory: return "brain"
        case .records: return "clock.arrow.circlepath"
        case .tasks: return "checklist"
        case .guide: return "book"
        case .general: return "slider.horizontal.3"
        case .permissions: return "lock.shield"
        case .touch: return "cursorarrow.click.2"
        case .typing: return "keyboard"
        case .ai: return "sparkles"
        case .projects: return "folder"
        }
    }
}

struct SettingsRootView: View {
    @ObservedObject var m: SettingsModel
    let history: History

    var body: some View {
        GeometryReader { proxy in
            if let progress = m.onboarding, !m.connectingAI {
                OnboardingView(m: m, progress: progress, scene: $m.guideScene, device: $m.device,
                               finish: { m.finishGuide() },
                               connectAI: { m.configureDuringGuide(.ai) },
                               openSettings: { m.finishGuide(.general) },
                               reportOptions: m.firstWelcome ? AnyView(FirstReportScope(m: m, projects: m.projects)) : nil,
                               practiceReturnTitle: m.practiceReturnTitle)
                    .id(ObjectIdentifier(progress))
            } else {
                HStack(spacing: 0) {
                    WorkspaceSidebar(m: m, compact: proxy.size.width < 1000)
                        .frame(width: proxy.size.width >= 1000 ? 202 : 166)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                }
                .sheet(isPresented: $m.showSearch) {
                    WorkspaceLookup(m: m, history: history)
                }
                .sheet(isPresented: $m.showReportSettings) {
                    ReportSettingsSheet(m: m)
                }
                .sheet(item: $m.matterDraft) { draft in
                    MatterDraftSheet(draft: draft, cancel: { m.matterDraft = nil },
                                     send: { m.confirmMatterDraft(draft.id) })
                }
            }
        }
        .frame(minWidth: 880, minHeight: 600)
        .background(DS.Workspace.paper)
        .foregroundStyle(DS.Workspace.ink)
        .tint(DS.Workspace.accent)
        .ignoresSafeArea()
    }

    @ViewBuilder private var content: some View {
        switch m.page {
        case .overview: WorkspaceOverview(m: m, history: history, store: m.dailyStore)
        case .daily: DailyPageHost(m: m, history: history)
        case .memory: MemoryPageHost(m: m, history: history)
        case .records: WorkspaceRecords(m: m, history: history, state: m.records)
        case .tasks: TasksPageHost(m: m, history: history)
        case .guide:
            GestureGuidePage(m: m, scene: $m.guideScene, device: $m.device, adjust: { scene in
                m.guideScene = scene
                switch scene {
                case .window, .desktop: m.navigate(.touch)
                case .typing: m.navigate(.typing)
                case .rewrite, .summary: m.navigate(.ai)
                }
            }, practice: { m.presentGuide(practice: true) })
        case .touch: TouchPage(m: m)
        case .typing: TypingPage(m: m)
        case .ai: AIPage(m: m)
        case .permissions: PermissionsPage(m: m)
        case .general: GeneralPage(m: m, projects: m.projects)
        case .projects: WorkspaceProjectsPage(m: m)
        }
    }
}

private struct WorkspaceSidebar: View {
    @ObservedObject var m: SettingsModel
    let compact: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if m.page.isPreference {
                row("chevron.left", m.preferencesBackTitle, height: 36) { m.backFromPreferences() }
                    .keyboardShortcut("[", modifiers: .command)
                    .padding(.bottom, 23)
                ForEach(SettingsPage.preferences) { item($0) }
                Spacer(minLength: 12)
                if !m.connectingAI {
                    row("arrow.counterclockwise", "重温引导") { m.presentGuide(practice: false) }
                }
            } else {
                Button { m.showSearch = true } label: {
                    HStack(spacing: compact ? 5 : 8) {
                        Image(systemName: "magnifyingglass").font(.system(size: 14))
                        Text("搜索全部").font(DS.Workspace.caption).lineLimit(1).fixedSize()
                        Spacer(minLength: 1)
                        Text(compact ? "⌘K" : "⌘ K").font(DS.Workspace.caption).fixedSize()
                    }
                    .foregroundStyle(DS.Workspace.secondary)
                    .padding(.horizontal, compact ? 8 : 11)
                    .frame(height: 36)
                    .background(DS.Workspace.paper, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(DS.Workspace.line))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("k", modifiers: .command)
                .accessibilityLabel("搜索全部")
                .padding(.bottom, 23)
                ForEach(SettingsPage.primary) { item($0) }
                Spacer(minLength: 12)
                item(.guide)
                row("gearshape", "设置") { m.navigate(.touch) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .padding(.top, 48).padding(.bottom, 20).padding(.horizontal, compact ? 10 : 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Workspace.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(DS.Workspace.line).frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(m.page.isPreference ? "设置导航" : "主导航")
    }

    private func item(_ page: SettingsPage) -> some View {
        let selected = page == m.page || (page == .general && m.page == .projects)
        return row(page.icon, page.title, selected: selected) { m.navigate(page) }
            .accessibilityIdentifier("workspace.\(page.rawValue)")
    }
    private func row(_ symbol: String, _ title: String, selected: Bool = false,
                     height: CGFloat = 41, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: compact ? 7 : 12) {
                Image(systemName: symbol).font(.system(size: 15))
                    .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.secondary)
                    .frame(width: 18)
                Text(title).font(.system(size: 13, weight: selected ? .medium : .regular))
                    .lineLimit(1).minimumScaleFactor(0.86)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 8 : 12)
            .frame(maxWidth: .infinity, minHeight: height)
            .contentShape(Rectangle())
            .foregroundStyle(selected ? DS.Workspace.ink : DS.Workspace.secondary)
            .background(selected ? DS.Workspace.navSelection : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(WorkspaceHoverStyle(enabled: !selected))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct WorkspaceHoverStyle: ButtonStyle {
    var enabled = true
    struct Face: View {
        let configuration: ButtonStyleConfiguration
        let enabled: Bool
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(DS.Workspace.ink.opacity(configuration.isPressed ? 0.10 : (enabled && hover ? 0.045 : 0)),
                            in: RoundedRectangle(cornerRadius: 9))
                .onHover { hover = $0 }
        }
    }
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, enabled: enabled) }
}

/// 日报追问独占录音期间，识别结果只交给发起它的草稿。
final class WorkspaceVoiceDraft: ObservableObject {
    static func missing(mic: Bool, speech: Bool) -> String {
        [mic ? nil : "麦克风", speech ? nil : "语音识别"].compactMap { $0 }.joined(separator: "和")
    }
    private var engine: SpeechEngine?
    private var completion: ((Result<String, Error>) -> Void)?
    func start(deliver: @escaping (Result<String, Error>) -> Void) -> (() -> Void)? {
        cancel()
        let missing = Self.missing(mic: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                                   speech: SFSpeechRecognizer.authorizationStatus() == .authorized)
        guard missing.isEmpty else {
            deliver(.failure(SpeechEngineError(message: "请到「设置 → 权限」开启\(missing)")))
            return nil
        }
        guard Coordinator.shared.isIdle, !SpeechEngine.shared.isRunning else {
            deliver(.failure(SpeechEngineError(message: "另一处正在听写，请先结束录音")))
            return nil
        }
        let capture = SpeechEngine.makePracticeEngine()
        capture.dictationMode = true
        engine = capture
        completion = deliver
        capture.onAutoEnd = { [weak self, weak capture] in
            guard let self, let capture, self.engine === capture else { return }
            capture.finish(timeout: 2) { [weak self, weak capture] result in
                guard let self, let capture, self.engine === capture else { return }
                let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
                self.resolve(text.isEmpty ? .failure(SpeechEngineError(message: capture.lastError ?? "没听清，请再试一次")) : .success(text))
            }
        }
        capture.onError = { [weak self, weak capture] error in
            guard let self, let capture, self.engine === capture else { return }
            self.resolve(.failure(SpeechEngineError(message: error)))
        }
        do {
            try capture.start(localeID: Settings.shared.localeID, contextualStrings: [], autoEnd: true)
        } catch {
            resolve(.failure(error))
            return nil
        }
        return { [weak self, weak capture] in
            guard let self, let capture, self.engine === capture else { return }
            self.cancel()
        }
    }
    private func resolve(_ result: Result<String, Error>) {
        let deliver = completion
        cancel()
        deliver?(result)
    }
    func cancel() {
        completion = nil
        engine?.cancel()
        engine = nil
    }
}

struct WorkspaceTaskComposer: View {
    @ObservedObject var m: SettingsModel
    @FocusState private var typing: Bool

    private var text: String { m.taskDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hint: String {
        let name = m.modelAgent.displayName
        if m.modelAgent.unattendedMode == nil {
            return "当前服务 \(name) 不支持新建自动任务。切换服务后返回，可继续编辑草稿。"
        }
        guard m.canUseCurrentService else {
            if m.serviceStarting || m.preparingService { return m.agentInfo }
            return "\(name) 尚未就绪。请在 AI 助手中设置，返回后可继续编辑草稿。"
        }
        switch m.taskPhase {
        case .editing:
            return "检查任务工具后才会发送，确认任务卡后才会创建。条件任务确认后先在本机试一次检查，通过才建好。"
        case .checking: return "正在连接 \(name) 并检查任务工具，最长 \(WorkspaceTaskConnection.checkLimitSeconds) 秒。草稿未发送。"
        case .cancelled: return "检查已取消，草稿未发送。"
        case .changed: return "设置或草稿有变，尚未发送。请核对后重新发送。"
        case .unavailable: return "本机任务工具暂不可用，已保留草稿。请稍后重试。"
        case .missingTools: return "未能确认 \(name) 的任务工具，草稿未发送。切换服务会保留草稿。"
        case .connectionFailed: return "未能连接 \(name)，草稿未发送。切换服务会保留草稿。"
        case .timedOut: return "检查 \(name) 的任务工具超时，草稿未发送。切换服务会保留草稿。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建任务").font(.system(size: 22, weight: .semibold))
            TextField("例如，每周五下午四点整理下周的评审议程", text: $m.taskDraft, axis: .vertical)
                .focused($typing).textFieldStyle(.plain).lineLimit(3...8).font(DS.Workspace.body)
                .padding(14).background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 10))
                .background { if typing && !m.taskDraft.isEmpty { DraftCursor().allowsHitTesting(false) } }
                .accessibilityLabel("告诉 AI 什么时候做、做什么")
                .disabled(m.taskPhase.checking)
            Text(hint)
                .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if m.taskPhase.checking {
                    ProgressView().controlSize(.small)
                    Spacer()
                    Button("取消检查") { m.cancelTaskCheck(); typing = true }
                } else {
                    Button(text.isEmpty ? "取消" : "放弃草稿") {
                        m.taskDraft = ""
                        m.composingTask = false
                    }
                    .accessibilityIdentifier("tasks.cancel")
                    Spacer()
                    if !m.taskServiceReady || m.taskPhase != .editing {
                        Button("切换 AI 服务") { m.switchTaskService() }
                    }
                    if m.taskServiceReady {
                        Button(m.taskPhase == .editing ? "发送给 \(m.service.agent.displayName)" : "重新检查并发送") {
                            m.submitTaskDraft()
                        }
                        .keyboardShortcut(.defaultAction).disabled(text.isEmpty)
                    }
                }
            }
        }
        .padding(24).frame(width: 490)
        .onExitCommand { m.composingTask = false }
        .onAppear { typing = true }
    }

    /// macOS 14 的 TextField 自动聚焦时会全选已有文字。只调整本表单首次聚焦的全选状态。
    private struct DraftCursor: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let anchor = NSView()
            DispatchQueue.main.async { [weak anchor] in
                guard let editor = anchor?.window?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return }
                let end = editor.string.utf16.count
                guard editor.selectedRange() == NSRange(location: 0, length: end) else { return }
                editor.setSelectedRange(NSRange(location: end, length: 0))
            }
            return anchor
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

/// 确认时只发送这份快照，不重新读取可能已经变化的事项或路径。
struct MatterDraft: Identifiable {
    let id = UUID()
    let prompt: String
}

private struct MatterDraftSheet: View {
    let draft: MatterDraft
    let cancel: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("确认发送到新对话的内容").font(DS.Workspace.section)
            ScrollView {
                Text(verbatim: draft.prompt)
                    .font(DS.Workspace.body).lineSpacing(5).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 16) {
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("发送到新对话", action: send).buttonStyle(.dsPrimary)
                    .accessibilityIdentifier("matter.send")
            }
        }
        .padding(24).frame(width: 600, height: 450)
        .foregroundStyle(DS.Workspace.ink).background(DS.Workspace.paper)
    }
}

/// 与 DreamSchedule 一样以当天计划时刻为界。显示最早可运行时间，不能承诺准点执行。
enum ReportTiming {
    static func next(now: Date, calendar: Calendar, hour: Int, lastRun: Date?, attempts: DreamAttempts?) -> String {
        guard let due = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) else {
            return "等待可用时段"
        }
        let today = attempts?.day == DreamSchedule.dayString(now, calendar) ? attempts : nil
        let time = String(format: "%02d:00", hour)
        if lastRun.map({ $0 >= due }) == true || (today?.failures ?? 0) >= DreamSchedule.maxFailures {
            return "下次 · 明天 " + time + " 后"
        }
        if now < due { return "下次 · 今天 " + time + " 后" }
        if let retry = today?.nextTry, retry > now {
            let parts = calendar.dateComponents([.hour, .minute], from: retry)
            return calendar.isDate(retry, inSameDayAs: now)
                ? String(format: "最早 %02d:%02d 重试", parts.hour ?? 0, parts.minute ?? 0)
                : "下次 · 明天 " + time + " 后"
        }
        return "已到计划时间，等待空闲"
    }
}

struct ReportSettingsSheet: View {
    @ObservedObject var m: SettingsModel
    var onboarding = false
    @ObservedObject private var dream = MemoryDream.shared
    @Environment(\.dismiss) private var dismiss
    private typealias W = DS.Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("整理设置").font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.dsPrimary).keyboardShortcut(.defaultAction)
            }
            HStack(spacing: 12) {
                Image(systemName: "clock").font(.system(size: 20, weight: .medium))
                    .foregroundStyle(W.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("自动整理日报和记忆").font(W.section)
                    if !m.keepHistory {
                        Text(m.dreamEnabled ? ReportScheduleCopy.paused : "记录保存已关闭")
                            .font(W.control).foregroundStyle(W.secondary)
                    } else if !m.dreamEnabled {
                        Text("仍可手动整理").font(W.control).foregroundStyle(W.secondary)
                    } else if !onboarding {
                        TimelineView(.everyMinute) { context in
                            Text(status(at: context.date)).font(W.control).foregroundStyle(W.secondary)
                        }
                    }
                }
                Spacer()
                if !m.keepHistory {
                    Button("开启记录保存") { m.keepHistory = true }.buttonStyle(.dsSecondary)
                }
                Picker("每天", selection: $m.dreamHour) {
                    ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                }
                .fixedSize().disabled(!m.dreamEnabled).accessibilityIdentifier("memory.schedule.hour")
                Toggle("自动整理日报和记忆", isOn: $m.dreamEnabled)
                    .toggleStyle(WorkspaceSwitchStyle()).labelsHidden().accessibilityLabel("自动整理日报和记忆")
                    .disabled(!m.keepHistory && !m.dreamEnabled)
            }
            .padding(.horizontal, 17).frame(height: 74)
            .background(W.paper, in: RoundedRectangle(cornerRadius: 14))
            if onboarding && (!m.dreamEnabled || !m.keepHistory) {
                VStack(spacing: 12) {
                    Image(systemName: "clock.badge.xmark").font(.system(size: 28)).foregroundStyle(W.muted)
                    Text(m.keepHistory ? "自动整理已关闭" : "需要开启记录保存").font(W.section)
                    Text(m.keepHistory ? "手动整理时仍会使用原来的项目范围。" : ReportScheduleCopy.manual)
                        .font(W.body).foregroundStyle(W.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(W.paper, in: RoundedRectangle(cornerRadius: 14))
            } else {
                DailyAgentsSettings(model: m.projects, firstRun: true)
                    .background(W.paper, in: RoundedRectangle(cornerRadius: 14))
            }
            // 看谁找过你：整理那一轮用已装的技能只读地查消息（读的是你的私聊和群，默认开，能关）。放在最下面一行，上面几块的位置不动
            HStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(W.accent).frame(width: 22).accessibilityHidden(true)
                Text("看谁找过你").font(W.section).fixedSize()
                Text("整理时用已装的技能只读地查谁 @ 了你、私聊里谁在等你回，只看不发")
                    .font(W.control).foregroundStyle(W.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Toggle("看谁找过你", isOn: $m.dreamInbox)
                    .toggleStyle(WorkspaceSwitchStyle()).labelsHidden().accessibilityLabel("整理时看谁找过你")
                    .accessibilityIdentifier("memory.schedule.inbox")
            }
            .padding(.horizontal, 17).frame(height: 46)
            .background(W.paper, in: RoundedRectangle(cornerRadius: 14))
            .help("后台整理时，用你已经装好的能读消息的技能（聊天、邮件）只读地查：上次看到的时间以后谁 @ 了你、私聊里谁在等你回。只查询，不发送；关掉后日报里没有「找过你的」这一节。")
        }
        .padding(20).frame(width: 690, height: 588)
        .foregroundStyle(W.ink).background(W.panel)
        .onExitCommand { dismiss() }
    }

    private func status(at now: Date) -> String {
        if dream.running { return "正在整理" }
        guard m.dreamEnabled else { return ReportScheduleCopy.disabled }
        guard m.keepHistory else { return ReportScheduleCopy.paused }
        let state = MemoryDream.readState()
        return ReportTiming.next(now: now, calendar: DreamDates.calendar, hour: m.dreamHour,
                                 lastRun: state.lastRun, attempts: state.attempts)
    }
}
