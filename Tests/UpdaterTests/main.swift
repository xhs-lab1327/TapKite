// UpdaterTests — 自动更新里本机说了算的部分（Sources/Updater.swift）：什么时候可以重启、重启后要不要弹窗口、界面上怎么说
//   scripts/test.sh UpdaterTests
// 不带 Sparkle，不联网。真的换一次版本见 docs/development.md「自动更新」。
import Foundation

var passed = 0
var failed = 0
func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}

print("▸ 什么时候可以重启")
let quiet = UpdateMoment(idle: 600)
check(quiet.allows(), "闲了十分钟、什么都没在做：可以")
check(!UpdateMoment(idle: 599).allows(), "还没闲够十分钟：不行")
check(!UpdateMoment(idle: 9000, voice: true).allows(), "手势或听写做到一半：不行")
check(!UpdateMoment(idle: 9000, working: true).allows(), "对话、整理或任务在跑：不行")
check(!UpdateMoment(idle: 9000, draft: true).allows(), "有没发出去的字：不行")
check(!UpdateMoment(idle: 9000, ready: false).allows(), "首次引导没走完：不行")
check(UpdateMoment(idle: 5).allows(after: 5), "调试时可以把等的时间改短")

print("▸ 重启后要不要弹窗口")
let suite = "tapkite.updater.tests"
let d = UserDefaults(suiteName: suite)!
d.removePersistentDomain(forName: suite)
let t = Date(timeIntervalSince1970: 1_800_000_000)
check(!UpdateRelaunch.take(d, now: t), "平时启动：照常显示")
UpdateRelaunch.mark(d, now: t)
check(UpdateRelaunch.take(d, now: t.addingTimeInterval(8)), "刚换完版本：不弹")
check(!UpdateRelaunch.take(d, now: t.addingTimeInterval(9)), "只管一次")
UpdateRelaunch.mark(d, now: t)
check(!UpdateRelaunch.take(d, now: t.addingTimeInterval(3600)), "没换成，过了很久你自己打开：照常显示")
UpdateRelaunch.mark(d, now: t)
check(!UpdateRelaunch.take(d, now: t.addingTimeInterval(-60)), "时钟往回拨过：照常显示")
d.removePersistentDomain(forName: suite)

print("▸ 界面上怎么说")
let u = AppUpdater()
u.start()
check(!u.available && u.menuTitle == nil, "自己编的那份：不带自动更新，菜单里也没有")
u.pretend(available: true)
check(u.buttonTitle == "检查更新" && u.menuTitle == nil && u.note != nil, "没有新版本")
u.automatic = false
check(u.note == nil, "关掉后不再说每天检查")
u.pretend(available: true, phase: .ready("0.16.0"))
check(u.note == "0.16.0 已下载，退出时装好", "关掉时已经下载好的：退出时换")
u.automatic = true
check(u.note == "0.16.0 已下载，空闲时或退出时装好" && u.buttonTitle == "现在更新", "下载好了")
check(u.menuTitle == "重启并更新到 0.16.0", "下载好了，菜单里能直接换")
u.pretend(available: true, phase: .found("0.16.0"))
check(u.buttonTitle == "查看更新" && u.menuTitle == "有新版本 0.16.0…", "不能自己装的新版本")

print(failed == 0 ? "✓ \(passed) 项全过" : "✗ \(failed) 项没过，\(passed) 项通过")
exit(failed == 0 ? 0 : 1)
