#!/bin/bash
# 拖动吸附测试（PRD 4.2、4.3；架构第 9 节 M4 的完成标志）。
#
# 让 Splitted 用合成的鼠标事件按住应用最前面那个窗口的标题栏，拖进指定分区再松手，然后看诊断日志里的结果。
# 合成拖动的入口只在 Debug 构建里有；运行前先启动 Debug 构建的 Splitted，并写好 layouts.json。
# 测试会移动鼠标指针，运行期间不要碰鼠标和触控板。
# 标题栏和内容区连在一起的窗口（实测备忘录、计算器）不跟着合成事件移动，只能手动测。
#
# 用法：scripts/drag-test.sh [-n 次数] [-z 分区] [-s 跨区终点] [-e | -r] [-c] <bundle id>...
#   -z  拖进优先级为几的分区，默认 2
#   -s  拖进 -z 的分区后按住 Option 接着拖到这个分区（PRD 4.3）
#   -e  松手前按 Esc，期望不吸附
#   -r  改为抓住右下角改大小，期望不显示分区、不吸附
#   -c  每次先完全退出再启动应用，拖它的第一个窗口（PRD 4.2：刚启动的应用第一次拖动就能吸附）。
#       不加 -c 时应用要已经开着一个窗口，测试反复拖同一个窗口。
# 例如：scripts/drag-test.sh -c -n 20 com.apple.Terminal com.apple.Notes
#
# 每次的结果：
#   snap.verified   吸附成功并通过校验期（-e、-r 以外的情况只有这个算成功）
#   cancelled       按了 Esc，没有吸附（-e 时算成功）
#   ignored         没有显示分区（-r 时算成功）
# 同时统计从窗口开始移动到显示分区面板的延迟（PRD 要求 100 毫秒内），以及从松手到设置完成的时间（200 毫秒内）。

set -euo pipefail

iterations=20
zone=2
span_to=""
mode=snap
cold=0
while getopts "n:z:s:erc" option; do
    case "$option" in
        n) iterations="$OPTARG" ;;
        z) zone="$OPTARG" ;;
        s) span_to="$OPTARG" ;;
        e) mode=escape ;;
        r) mode=resize ;;
        c) cold=1 ;;
        *) sed -n '2,22p' "$0"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
if [ $# -eq 0 ]; then
    sed -n '2,22p' "$0"
    exit 2
fi

log="$HOME/Library/Logs/Splitted/splitted.log"
if ! pgrep -xq Splitted; then
    echo "Splitted 没有在运行。" >&2
    exit 1
fi

now_ms() {
    perl -MTime::HiRes=time -e 'printf "%d", time * 1000'
}

# 日志行开头的时间换成当天的毫秒数。
line_ms() {
    local h m s ms
    read -r h m s ms <<<"$(sed -E 's/^[0-9-]+T([0-9]{2}):([0-9]{2}):([0-9]{2})\.([0-9]{3}).*/\1 \2 \3 \4/' <<<"$1")"
    echo $(((10#$h * 3600 + 10#$m * 60 + 10#$s) * 1000 + 10#$ms))
}

log_since() {
    local size
    size=$(stat -f %z "$log")
    # 日志轮转后从新文件开头读。
    [ "$size" -lt "$1" ] && set -- 0
    tail -c +$(($1 + 1)) "$log"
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

# 等日志里出现符合条件的行，超时返回空。
wait_for_line() {
    local offset="$1" pattern="$2" timeout_ms="$3" deadline line
    deadline=$(($(now_ms) + timeout_ms))
    while [ "$(now_ms)" -lt "$deadline" ]; do
        line=$(log_since "$offset" | grep -E -- "$pattern" | head -n 1 || true)
        if [ -n "$line" ]; then
            echo "$line"
            return
        fi
        sleep 0.05
    done
}

post_drag() {
    local bundle="$1" extra=""
    [ -n "$span_to" ] && extra+=", spanTo: \"$span_to\""
    [ "$mode" = escape ] && extra+=", escape: \"1\""
    [ "$mode" = resize ] && extra+=", resize: \"1\""
    osascript -l JavaScript -e "ObjC.import('Foundation');
        \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
            'io.github.yinanzhaoxometry.splitted.debug.drag', \$(), \$({bundle: '$bundle', zone: '$zone'$extra}), true)" >/dev/null
}

# 拖一次，输出“结果 分区面板延迟 松手到设置完成”，没有的项为 -。
drag_once() {
    local bundle="$1" offset started window line released outcome began latency applied total
    # 让窗口到最前面；还被挡住时 Splitted 不会拖，结果是 error:covered…。
    osascript -e "tell application id \"$bundle\" to activate" >/dev/null 2>&1 || true
    sleep 0.3
    offset=$(stat -f %z "$log")
    post_drag "$bundle"
    started=$(wait_for_line "$offset" " debug\.drag bundle=$bundle " 3000)
    if [ -z "$started" ]; then
        echo "noResponse - -"
        return
    fi
    if grep -q " error=" <<<"$started"; then
        echo "error:$(sed -E 's/.* error=//; s/ /_/g' <<<"$started") - -"
        return
    fi
    window=$(sed -nE 's/.* window=([0-9]+).*/\1/p' <<<"$started")

    if [ "$mode" = resize ]; then
        began=$(wait_for_line "$offset" " drag\.began .* window=$window " 2500)
        [ -n "$began" ] && echo "began - -" || echo "ignored - -"
        return
    fi

    released=$(wait_for_line "$offset" " drag\.released .* window=$window " 5000)
    began=$(log_since "$offset" | grep -E " drag\.began .* window=$window " | head -n 1 || true)
    latency=$(sed -nE 's/.* latencyMs=([0-9]+).*/\1/p' <<<"$began")
    [ -z "$latency" ] && latency="-"
    if [ -z "$released" ]; then
        echo "noRelease $latency -"
        return
    fi
    outcome=$(sed -nE 's/.* outcome=([a-z]+).*/\1/p' <<<"$released")

    if [ "$mode" = escape ]; then
        sleep 0.8
        # 不用 grep -q：它提前退出会让 tail 收到 SIGPIPE，pipefail 下整个判断变成假。
        if log_since "$offset" | grep -E " snap\.applied .* window=$window reason=drag " >/dev/null; then
            echo "snapped $latency -"
        else
            echo "$outcome $latency -"
        fi
        return
    fi
    if [ "$outcome" != snap ]; then
        echo "$outcome $latency -"
        return
    fi

    line=$(wait_for_line "$offset" " (snap\.(verified|gaveUp|failed|userMoved|unreadable|windowGone)|drag\.skipped) .* window=$window " 4000)
    if [ -z "$line" ]; then
        echo "noSnapResult $latency -"
        return
    fi
    applied=$(log_since "$offset" | grep -E " snap\.applied .* window=$window reason=drag " | head -n 1 || true)
    total="-"
    [ -n "$applied" ] && total=$(($(line_ms "$applied") - $(line_ms "$released")))
    echo "$(sed -E 's/^[^ ]+ [A-Z]+ ([a-zA-Z.]+) .*/\1/' <<<"$line") $latency $total"
}

# 冷启动应用，等它的第一个标准窗口出现并且自动归位结束。
launch_fresh() {
    local bundle="$1" offset
    quit_app "$bundle"
    sleep 0.5
    offset=$(stat -f %z "$log")
    open -b "$bundle"
    if [ -z "$(wait_for_line "$offset" " window\.discovered bundle=$bundle .* standard=true" 10000)" ]; then
        return 1
    fi
    # 子角色还没就绪的 notStandard 不算结局。
    wait_for_line "$offset" \
        " (snap\.(verified|gaveUp|failed|userMoved|unreadable|windowGone) bundle=$bundle |autoPlace\.skipped bundle=$bundle .* reason=(disabled|fullScreen|minimized|appHidden|noFrame|offScreen|noLayout|userMoving) )" \
        4000 >/dev/null
    return 0
}

expected=snap.verified
[ "$mode" = escape ] && expected=cancelled
[ "$mode" = resize ] && expected=ignored

failed=0
for bundle in "$@"; do
    if ! osascript -e "id of application id \"${bundle}\"" >/dev/null 2>&1; then
        echo "${bundle}：找不到这个应用，跳过" >&2
        failed=1
        continue
    fi
    if [ "$cold" = 0 ] && ! is_running "$bundle"; then
        open -b "$bundle"
        sleep 3
    fi
    echo "${bundle}：拖动 ${iterations} 次（分区 ${zone}${span_to:+ 跨到 $span_to}，模式 ${mode}$([ "$cold" = 1 ] && echo "，每次冷启动")）"
    succeeded=0 slow_overlay=0 slow_snap=0
    for i in $(seq 1 "$iterations"); do
        if [ "$cold" = 1 ] && ! launch_fresh "$bundle"; then
            printf "  %3d/%d  %-16s\n" "$i" "$iterations" "noWindow"
            continue
        fi
        read -r outcome latency total <<<"$(drag_once "$bundle")"
        [ "$outcome" = "$expected" ] && succeeded=$((succeeded + 1))
        [ "$latency" != "-" ] && [ "$latency" -gt 100 ] && slow_overlay=$((slow_overlay + 1))
        [ "$total" != "-" ] && [ "$total" -gt 200 ] && slow_snap=$((slow_snap + 1))
        printf "  %3d/%d  %-16s 分区面板 %4s ms  松手到设置完成 %4s ms\n" "$i" "$iterations" "$outcome" "$latency" "$total"
        sleep 0.3
    done
    [ "$cold" = 1 ] && quit_app "$bundle"
    echo "  结果：符合预期（${expected}）${succeeded}/${iterations}，分区面板超过 100 ms ${slow_overlay} 次，设置超过 200 ms ${slow_snap} 次"
    if [ "$succeeded" -ne "$iterations" ] || [ $((slow_overlay + slow_snap)) -gt 0 ]; then
        failed=1
    fi
done

exit "$failed"
