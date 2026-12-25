import SwiftUI

/// 设置窗口里的统计卡片（按设计系统 DS 画）：数据都从本机的语音记录、对话记录算，不联网
enum UsageStats {
    /// 近 days 天每天几条（最后一个是今天）
    static func daily<T>(_ items: [T], date: (T) -> Date, days: Int = 14) -> [Int] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var out = Array(repeating: 0, count: days)
        for it in items {
            guard let d = cal.dateComponents([.day], from: cal.startOfDay(for: date(it)), to: today).day, d >= 0, d < days else { continue }
            out[days - 1 - d] += 1
        }
        return out
    }

    static func dayLabel(daysAgo: Int) -> String {
        let d = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let f = DateFormatter(); f.dateFormat = "M/d"
        return f.string(from: d)
    }

    static func voiceKinds(_ v: [VoiceRecord]) -> [(label: String, value: Int, tone: DS.Tone)] {
        [("说话输入", v.filter { $0.kind == .dictation }.count, .accent),
         ("AI", v.filter { $0.kind == .ai }.count, .info),
         ("指令", v.filter { $0.kind == .command }.count, .ok)]
    }

    /// 对话按后端分：最多三家，其余并成「其他」
    static func agents(_ c: [ConversationRecord]) -> [(label: String, value: Int, tone: DS.Tone)] {
        let counts = Dictionary(grouping: c, by: \.agent).mapValues(\.count).sorted { $0.value > $1.value }
        let tones: [DS.Tone] = [.accent, .info, .ok]
        var out = counts.prefix(3).enumerated().map { (i, kv) in (label: kv.key, value: kv.value, tone: tones[i]) }
        let rest = counts.dropFirst(3).reduce(0) { $0 + $1.value }
        if rest > 0 { out.append((label: "其他", value: rest, tone: .neutral)) }
        return out
    }
}

/// 通用页：最近 14 天用了多少次、用在哪
struct UsageOverview: View {
    @ObservedObject var history: History

    var body: some View {
        let daily = zip(UsageStats.daily(history.voice, date: \.date), UsageStats.daily(history.conversations, date: \.started)).map { $0 + $1 }
        let kinds = UsageStats.voiceKinds(history.voice) + [("对话", history.conversations.count, .neutral)]
        HStack(alignment: .top, spacing: DS.Space.m) {
            DSChartCard(title: "用在哪") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: kinds, centerLabel: "次")
                        .frame(width: 84, height: 84)
                    DSLegend(items: kinds)
                }
            }
            .frame(width: 268)
            .dsAppear(0)
            DSChartCard(title: "近 14 天", trailing: "共 \(daily.reduce(0, +)) 次 · 今天 \(daily.last ?? 0) 次") {
                DSBarChart(values: daily, startLabel: UsageStats.dayLabel(daysAgo: daily.count - 1), height: 70)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)
        }
        .frame(height: 150)
    }
}

/// 对话记录页顶部：每天几段对话、用的哪个后端
struct ConversationStatsBand: View {
    @ObservedObject var history: History

    var body: some View {
        let daily = UsageStats.daily(history.conversations, date: \.started)
        let agents = UsageStats.agents(history.conversations)
        let rounds = history.conversations.reduce(0) { $0 + $1.turns.filter { $0.role == .user }.count }
        HStack(alignment: .top, spacing: DS.Space.m) {
            DSChartCard(title: "后端") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: agents, centerLabel: "段", lineWidth: 10)
                        .frame(width: 70, height: 70)
                    DSLegend(items: agents)
                }
            }
            .frame(width: 268)
            .dsAppear(0)
            DSChartCard(title: "近 14 天对话", trailing: "共 \(daily.reduce(0, +)) 段 · \(rounds) 轮提问") {
                DSBarChart(values: daily, startLabel: UsageStats.dayLabel(daysAgo: daily.count - 1), height: 56)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)
        }
        .frame(height: 132)
        .padding(.horizontal, DS.Space.l).padding(.top, DS.Space.m).padding(.bottom, DS.Space.s)
    }
}

/// 语音记录页顶部：说了多少、哪类、成功率
struct VoiceStatsBand: View {
    @ObservedObject var history: History

    var body: some View {
        let v = history.voice
        let daily = UsageStats.daily(v, date: \.date)
        let kinds = UsageStats.voiceKinds(v)
        let okRate = v.isEmpty ? 0 : Int((Double(v.filter(\.ok).count) / Double(v.count) * 100).rounded())
        HStack(alignment: .top, spacing: DS.Space.m) {
            DSChartCard(title: "类型") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: kinds, centerLabel: "句", lineWidth: 10)
                        .frame(width: 70, height: 70)
                    DSLegend(items: kinds)
                }
            }
            .frame(width: 250)
            .dsAppear(0)
            DSChartCard(title: "近 14 天", trailing: "共 \(daily.reduce(0, +)) 句") {
                DSBarChart(values: daily, startLabel: UsageStats.dayLabel(daysAgo: daily.count - 1), height: 56)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)
            DSChartCard(title: "听懂并做成") {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(okRate)").font(DS.Font.number(26)).foregroundStyle(okRate >= 90 ? DS.Color.ok : DS.Color.text)
                            .contentTransition(.numericText(value: Double(okRate)))
                        Text("%").font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text2)
                    }
                    DSProgressBar(value: Double(okRate) / 100, tone: okRate >= 90 ? .ok : .accent)
                }
            }
            .frame(width: 150)
            .dsAppear(2)
        }
        .frame(height: 132)
        .padding(.horizontal, DS.Space.l).padding(.top, DS.Space.m).padding(.bottom, DS.Space.s)
    }
}
