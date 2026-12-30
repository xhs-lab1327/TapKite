#!/bin/bash
# 在全新环境中运行现有样例导出、整窗断言和离屏截图。只保留日志与 PNG。
set -euo pipefail
umask 077
if (( $# > 1 )); then
    echo "用法：$0 [尚不存在的输出目录]" >&2
    exit 2
fi
if [[ ! -x /usr/bin/sandbox-exec ]]; then
    echo "未找到 sandbox-exec，无法阻止测试进程连接网络。" >&2
    exit 1
fi
read -ra modes <<< "${TAPKITE_WORKSPACE_MODES:-light}"
pages="${TAPKITE_WORKSPACE_PAGES-home daily memory tasks}"
if [[ "$pages" == *[!a-z0-9\ -]* ]]; then
    echo "请用空格分隔页面名称。" >&2
    exit 2
fi
if (( ! ${#modes[@]} )); then
    echo "至少指定一种窗口外观。" >&2
    exit 2
fi
for mode in "${modes[@]}"; do
    case "$mode" in
        light|dark|small-light|small-dark) ;;
        *) echo "不支持的窗口外观 $mode" >&2; exit 2 ;;
    esac
done
if (( $# )); then
    output="$1"
    [[ "$output" == /* ]] || output="$PWD/$output"
    mkdir -p "$(dirname "$output")"
    mkdir "$output"
    output="$(cd "$output" && pwd -P)"
fi
cd "$(dirname "$0")/../.."
if (( ! $# )); then
    mkdir -p build
    output="$(mktemp -d "$PWD/build/workspace-tests.XXXXXXXX")"
fi
echo "整窗验收输出　$output"
scratch="$(mktemp -d /private/tmp/TapKiteUI.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/home" "$scratch/tmp"
clean=(/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8
       HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
       GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null)
offline=(/usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip "*:*")) (deny device-microphone)')

logged() {
    local name="$1"
    shift
    echo "运行 $name"
    "$@" > "$output/$name.log" 2>&1 || {
        tail -n 30 "$output/$name.log" >&2
        echo "未通过，请查看 $output/$name.log" >&2
        exit 1
    }
    tail -n 1 "$output/$name.log"
}

# 编译三份既有测试的入口，直接用其导出功能。两个资料库测试共用对话目录。
compiler=(/usr/bin/swiftc -j 4 -Onone -swift-version 5 -target arm64-apple-macos14.0
          -framework Cocoa -framework SwiftUI)
common=(Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift
        Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift
        Sources/History.swift Sources/DesignSystem.swift)
reports=(Sources/MemoryEvidence.swift Sources/Matters.swift Sources/DreamGuard.swift Sources/DreamReport.swift
         Sources/MemoryDream.swift Sources/AgentSessions.swift Sources/DreamProjects.swift Sources/MarkdownText.swift)
export_sample() {
    local suite="$1" target="$2"
    shift 2
    logged "$suite-build" "${clean[@]}" "${compiler[@]}" "${common[@]}" "$@" \
        "Tests/$suite/main.swift" -o "$scratch/$suite"
    logged "$suite" "${clean[@]}" "$target" "${offline[@]}" "$scratch/$suite"
}
export_sample DailyPageTests DAILY_PAGE_EXPORT_SAMPLE_DIR="$scratch/reports" "${reports[@]}" \
    -framework WebKit -framework MapKit Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift \
    Sources/AICanvasSandbox.swift Sources/AICardViews.swift Sources/RecordConversations.swift Sources/Daily*.swift
export_sample MemoryPageTests TAPKITE_LIBRARY_FIXTURE_DIR="$scratch/library" "${reports[@]}" \
    Sources/MemorySources.swift Sources/MemoryPage.swift
export_sample TasksPageTests TAPKITE_LIBRARY_FIXTURE_DIR="$scratch/library" \
    Sources/TaskStore.swift Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift \
    Sources/TaskRecovery.swift Sources/TasksDisplay.swift Sources/TasksPageRecords.swift Sources/TaskDetailView.swift Sources/TasksPage.swift

# 两轮各自由 run.sh 创建新的临时应用、HOME 和样例副本。仅复用本轮生成的可执行文件。
workspace=("${clean[@]}" TAPKITE_WORKSPACE_BUILD="$scratch/workspace"
           TAPKITE_WORKSPACE_REPORTS="$scratch/reports" TAPKITE_WORKSPACE_LIBRARY="$scratch/library")
logged WorkspaceTests "${workspace[@]}" /bin/bash Tests/WorkspaceTests/run.sh
render=(TAPKITE_WORKSPACE_REUSE=1 TAPKITE_WORKSPACE_SNAPSHOTS="$output/screens" TAPKITE_WORKSPACE_MODES="${modes[*]}")
if [[ -n "$pages" ]]; then render+=(TAPKITE_WORKSPACE_PAGES="$pages"); fi
logged Screenshots "${workspace[@]}" "${render[@]}" /bin/bash Tests/WorkspaceTests/run.sh
for mode in "${modes[@]}"; do
    dir="$output/screens/$mode"
    if [[ -z "$(find "$dir" -type f -name '*.png' -size +0c -print)" ]]; then
        echo "缺少截图 $dir" >&2
        exit 1
    fi
    case "$pages" in
        ''|trial|interaction|edges|scope|service-trace|service-controls|'trial interaction') continue ;;
    esac
    read -ra requested <<< "$pages"
    for page in "${requested[@]}"; do
        if [[ ! -s "$dir/$page.png" ]]; then
            echo "缺少截图 $dir/$page.png" >&2
            exit 1
        fi
    done
done
echo "通过。截图位于 $output/screens"
