#!/bin/bash
# 冷启动测试（PRD 第 6 节；架构第 9 节 M2 的完成标志）。
#
# 对每个应用反复执行：完全退出 → 启动 → 等 Splitted 的诊断日志里出现这个应用的第一个标准窗口。
# 运行前先启动 Splitted 并授予辅助功能权限。测试会反复启动和退出所列应用，不要列正在使用的应用。
#
# 用法：scripts/cold-launch-test.sh [-n 次数] [-t 每次等待秒数] <bundle id>...
# 例如：scripts/cold-launch-test.sh -n 50 com.apple.Notes com.apple.Terminal com.apple.calculator
#
# 结果按发现方式分开统计：
#   enumeration / notification  监听正常工作（注册后立即枚举到，或收到窗口创建通知）
#   focus / reconciler          窗口创建通知漏了，靠焦点通知或 2 秒一次的对账才发现
#   missing                     超时仍未发现

set -euo pipefail

iterations=50
timeout=10
while getopts "n:t:" option; do
    case "$option" in
        n) iterations="$OPTARG" ;;
        t) timeout="$OPTARG" ;;
        *) sed -n '2,15p' "$0"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
if [ $# -eq 0 ]; then
    sed -n '2,15p' "$0"
    exit 2
fi

log="$HOME/Library/Logs/Splitted/splitted.log"
if ! pgrep -xq Splitted; then
    echo "Splitted 没有在运行。" >&2
    exit 1
fi
if [ ! -f "$log" ]; then
    echo "找不到诊断日志：$log" >&2
    exit 1
fi

now_ms() {
    perl -MTime::HiRes=time -e 'printf "%d", time * 1000'
}

is_running() {
    [ "$(osascript -e "application id \"$1\" is running" 2>/dev/null)" = "true" ]
}

# 只用 AppleScript 正常退出，从不强制结束进程：应用 30 秒内没退出就中止整个测试，由人来处理。
quit_app() {
    local bundle="$1"
    is_running "$bundle" || return 0
    osascript -e "tell application id \"${bundle}\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 300); do
        is_running "$bundle" || return 0
        sleep 0.1
    done
    echo "${bundle} 30 秒内没有退出（可能弹出了需要确认的对话框），测试中止。" >&2
    exit 1
}

failed=0
for bundle in "$@"; do
    if ! osascript -e "id of application id \"${bundle}\"" >/dev/null 2>&1; then
        echo "${bundle}：找不到这个应用，跳过" >&2
        failed=1
        continue
    fi
    echo "${bundle}：冷启动 ${iterations} 次"
    enumeration=0 notification=0 focus=0 reconciler=0 missing=0
    latencies=()
    for i in $(seq 1 "$iterations"); do
        quit_app "$bundle"
        sleep 0.5
        offset=$(stat -f %z "$log")
        started=$(now_ms)
        open -b "$bundle"
        source=""
        deadline=$((started + timeout * 1000))
        while [ "$(now_ms)" -lt "$deadline" ]; do
            # 日志轮转后从新文件开头读。
            size=$(stat -f %z "$log")
            [ "$size" -lt "$offset" ] && offset=0
            line=$(tail -c +$((offset + 1)) "$log" \
                | grep -F " window.discovered bundle=$bundle " \
                | grep -F " standard=true" \
                | head -n 1 || true)
            if [ -n "$line" ]; then
                source=$(sed -E 's/.* source=([a-z]+).*/\1/' <<<"$line")
                break
            fi
            sleep 0.05
        done
        elapsed=$(($(now_ms) - started))
        case "$source" in
            enumeration) enumeration=$((enumeration + 1)) ;;
            notification) notification=$((notification + 1)) ;;
            focus) focus=$((focus + 1)) ;;
            reconciler) reconciler=$((reconciler + 1)) ;;
            *) missing=$((missing + 1)); source="missing" ;;
        esac
        [ "$source" != "missing" ] && latencies+=("$elapsed")
        printf "  %3d/%d  %-12s %5d ms\n" "$i" "$iterations" "$source" "$elapsed"
    done
    quit_app "$bundle"

    if [ ${#latencies[@]} -gt 0 ]; then
        sorted=$(printf "%s\n" "${latencies[@]}" | sort -n)
        median=$(sed -n "$(((${#latencies[@]} + 1) / 2))p" <<<"$sorted")
        slowest=$(tail -n 1 <<<"$sorted")
    else
        median="-" slowest="-"
    fi
    echo "  结果：enumeration=$enumeration notification=$notification focus=$focus reconciler=$reconciler missing=$missing"
    echo "  从启动到发现：中位数 ${median} ms，最慢 ${slowest} ms"
    if [ $((focus + reconciler + missing)) -gt 0 ]; then
        failed=1
    fi
done

exit "$failed"
