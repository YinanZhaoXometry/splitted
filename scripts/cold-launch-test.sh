#!/bin/bash
# 冷启动测试（PRD 第 6 节；架构第 9 节 M2 的完成标志）。
#
# 对每个应用反复执行：完全退出 → 启动 → 等 Splitted 的诊断日志里出现这个应用的第一个标准窗口。
# 运行前先启动 Splitted 并授予辅助功能权限。测试会反复启动和退出所列应用，不要列正在使用的应用。
#
# 用法：scripts/cold-launch-test.sh [-n 次数] [-t 每次等待秒数] [-p] <bundle id>...
# 例如：scripts/cold-launch-test.sh -n 50 com.apple.Notes com.apple.Terminal com.apple.calculator
#
# 结果按发现方式分开统计：
#   enumeration / notification  监听正常工作（注册后立即枚举到，或收到窗口创建通知）
#   focus / reconciler          窗口创建通知漏了，靠焦点通知或 2 秒一次的对账才发现
#   missing                     超时仍未发现
#
# -p：同时检查自动归位（M3 的完成标志，PRD 4.4）。需要先写好 layouts.json。每次还要等到这个窗口的
# 校验期结束，统计归位结果（snap.verified 才算成功），以及从发现窗口到设置完成用了多久（要求 1 秒内）。

set -euo pipefail

iterations=50
timeout=10
placement=0
while getopts "n:t:p" option; do
    case "$option" in
        n) iterations="$OPTARG" ;;
        t) timeout="$OPTARG" ;;
        p) placement=1 ;;
        *) sed -n '2,18p' "$0"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
if [ $# -eq 0 ]; then
    sed -n '2,18p' "$0"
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

# 等这个应用第一个归位结果：校验期的结局，或者不归位的原因（子角色还没就绪的 notStandard 不算结局）。
# 输出“结果 从发现到设置完成的毫秒数”，超时输出“missing -”。
wait_for_placement() {
    local bundle="$1" offset="$2" deadline=$(($(now_ms) + timeout * 1000 + 3000))
    local chunk line event waited applied
    while [ "$(now_ms)" -lt "$deadline" ]; do
        chunk=$(tail -c +$((offset + 1)) "$log")
        line=$(grep -F " bundle=$bundle " <<<"$chunk" \
            | grep -E " (snap\.(verified|gaveUp|failed|userMoved|unreadable|windowGone)|autoPlace\.skipped) " \
            | grep -v "reason=notStandard" \
            | head -n 1 || true)
        if [ -n "$line" ]; then
            event=$(sed -E 's/^[^ ]+ [A-Z]+ ([a-zA-Z.]+) .*/\1/' <<<"$line")
            [ "$event" = "autoPlace.skipped" ] && event="skipped:$(sed -E 's/.* reason=([a-zA-Z]+).*/\1/' <<<"$line")"
            waited=$(grep -F " autoPlace.target bundle=$bundle " <<<"$chunk" | head -n 1 | sed -nE 's/.* waitedMs=([0-9]+).*/\1/p')
            applied=$(grep -F " snap.applied bundle=$bundle " <<<"$chunk" | head -n 1 | sed -nE 's/.* elapsedMs=([0-9]+).*/\1/p')
            if [ -n "$waited" ] && [ -n "$applied" ]; then
                echo "$event $((waited + applied))"
            else
                echo "$event -"
            fi
            return
        fi
        sleep 0.1
    done
    echo "missing -"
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
    verified=0 unplaced=0 slow=0
    latencies=()
    placements=()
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
        if [ "$placement" = 1 ]; then
            read -r outcome placed_ms <<<"$(wait_for_placement "$bundle" "$offset")"
            if [ "$outcome" = "snap.verified" ]; then
                verified=$((verified + 1))
            else
                unplaced=$((unplaced + 1))
            fi
            if [ "$placed_ms" != "-" ]; then
                placements+=("$placed_ms")
                [ "$placed_ms" -gt 1000 ] && slow=$((slow + 1))
            fi
            printf "  %3d/%d  %-12s %5d ms  %-16s %s ms\n" "$i" "$iterations" "$source" "$elapsed" "$outcome" "$placed_ms"
        else
            printf "  %3d/%d  %-12s %5d ms\n" "$i" "$iterations" "$source" "$elapsed"
        fi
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
    if [ "$placement" = 1 ]; then
        if [ ${#placements[@]} -gt 0 ]; then
            sorted=$(printf "%s\n" "${placements[@]}" | sort -n)
            median=$(sed -n "$(((${#placements[@]} + 1) / 2))p" <<<"$sorted")
            slowest=$(tail -n 1 <<<"$sorted")
        else
            median="-" slowest="-"
        fi
        echo "  归位：verified=$verified 其他=$unplaced 超过 1 秒=$slow"
        echo "  从发现到设置完成：中位数 ${median} ms，最慢 ${slowest} ms"
        if [ $((unplaced + slow)) -gt 0 ]; then
            failed=1
        fi
    fi
done

exit "$failed"
