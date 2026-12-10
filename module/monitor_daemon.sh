#!/system/bin/sh
# monitor_daemon.sh —— 内存时序采集后台循环。
#
# 由 service.sh（开机）或 monitor 页（开关）启停。采样一行/次：
#   时间 MemAvailable PSI-some10 PSI-total zram-used swapfile-used
# 追加到 monitor.log，超过 512KB 截断保留后半。
#
# 用法: monitor_daemon.sh start|stop|status
# 开关与间隔读 config.conf: monitor_capture / monitor_interval_sec（每轮重读，改了即生效）。

M=${0%/*}
[ -d "$M" ] || M=.
. "$M/lib.sh"
LOG="$M/monitor_daemon.log"
CAP_LOG="$M/monitor.log"
PIDFILE="$M/monitor.pid"
CAP_LIMIT=524288   # 512KB 截断线
CAP_KEEP=262144    # 截断后保留前半... 尾半

is_running() {
    [ -f "$PIDFILE" ] || return 1
    pid=$(cat "$PIDFILE" 2>/dev/null)
    [ -n "$pid" ] && [ -d "/proc/$pid" ] && grep -q monitor_daemon "/proc/$pid/cmdline" 2>/dev/null
}

# 采样行是给 AI/调试工作流消费的，schema 放文件头，键带单位，值恒为数字：
#   ts avail_kb psi10 psi_total zram_b sf_kb
# psi10 = some avg10（%），psi_total = some 累计 tick 数（差分可得高峰时段）
sample_once() {
    eval "$(awk '/MemAvailable/{printf "avail=%s", $2}' /proc/meminfo)"
    eval "$(awk '/^some avg10/{a10=$2; sub(/avg10=/,"",a10); tot=$NF; sub(/total=/,"",tot);
                 printf "psi10=%s psi_total=%s", a10, tot; exit}' /proc/pressure/memory)"
    zram_b=$(awk 'NR==1{print $3}' /sys/block/zram0/mm_stat 2>/dev/null)
    sf_kb=$(awk -v f=/data/swap.img '$1==f{print $4}' /proc/swaps 2>/dev/null)
    echo "ts=$(date '+%Y-%m-%d %H:%M:%S') avail_kb=${avail:-0} psi10=${psi10:-0} psi_total=${psi_total:-0} zram_b=${zram_b:-0} sf_kb=${sf_kb:-0}" \
        >> "$CAP_LOG"
    # 大小治理：超限保留尾部
    size=$(wc -c < "$CAP_LOG" 2>/dev/null || echo 0)
    if [ "$size" -gt "$CAP_LIMIT" ]; then
        tail -c "$CAP_KEEP" "$CAP_LOG" > "$CAP_LOG.tmp" && mv -f "$CAP_LOG.tmp" "$CAP_LOG"
    fi
}

case "$1" in
    start|stop|status) ;;
    -h|--help|"")
        echo "用法: monitor_daemon.sh start|stop|status"
        [ -n "$1" ] && exit 0 || exit 1
        ;;
esac

case "$1" in
    start)
        if is_running; then
            log "already running pid=$(cat "$PIDFILE")"
            exit 0
        fi
        [ "$(conf_get monitor_capture)" = "1" ] || { log "capture disabled"; exit 0; }
        # 后台脱离：stdout/stderr 必须脱离会话（否则 adb/shell 等后台进程到超时），
        # 父子进程组分离让 service.sh 退出不影响循环
        (
            trap 'rm -f "$PIDFILE"; exit 0' TERM INT
            echo $$ > "$PIDFILE"
            log "started pid=$$"
            [ -s "$CAP_LOG" ] || echo "# schema: ts avail_kb psi10(%) psi_total(ticks) zram_b sf_kb" >> "$CAP_LOG"
            while :; do
                interval=$(conf_get monitor_interval_sec)
                case "$interval" in ''|*[!0-9]*) interval=10 ;; esac
                [ "$interval" -lt 1 ] && interval=1
                sample_once
                sleep "$interval"
            done
        ) >/dev/null 2>&1 </dev/null &
        # setsid 脱离调用方会话：WebUI 的 exec 和 adb shell 都不等这个后台进程
        if [ -x /system/bin/setsid ] && is_running; then
            pid=$(cat "$PIDFILE")
            kill -STOP "$pid" 2>/dev/null
            /system/bin/setsid "$pid" 2>/dev/null || true
            kill -CONT "$pid" 2>/dev/null
        fi
        exit 0
        exit 0
        ;;
    stop)
        if is_running; then
            kill "$(cat "$PIDFILE")" 2>>"$LOG" && log "stopped"
        fi
        rm -f "$PIDFILE"
        exit 0
        ;;
    status)
        if is_running; then echo "running pid=$(cat "$PIDFILE")"; else echo "stopped"; fi
        exit 0
        ;;
    *)
        echo "用法: monitor_daemon.sh start|stop|status" >&2
        exit 1
        ;;
esac
