#!/system/bin/sh
# 热安装后立即执行：重新加载算法模块，按 config.conf 校正 zram。
#
# 注意：此时系统的 zram 通常已经初始化并启用了 swap，直接改会 -EBUSY。
# 所以这里只做安全的事：
#   1. 确保 .ko 已加载（新版本可能换了 ko）
#   2. zram_disabled=1 时拆掉 zram（热安装后要立刻尊重用户的关闭意图）
#   3. 算法不符且 swap 未启用时才切换；swap 在用就留给下次开机

MODDIR=${0%/*}
CONF="$MODDIR/config.conf"
LOG="$MODDIR/hot_apply.log"
log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

conf_get() {
    [ -f "$CONF" ] || return 1
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONF" \
        | tail -n 1 | tr -d ' \r'
}

log "=== hot apply ==="

for m in lz4k lz4kd lz4k_oplus; do
    if [ -f "$MODDIR/ko/$m.ko" ]; then
        insmod "$MODDIR/ko/$m.ko" 2>/dev/null
        log "insmod $m"
    fi
done

# 关闭虚拟内存
if [ "$(conf_get zram_disabled)" = "1" ]; then
    log "zram_disabled=1, tearing down zram"
    if [ -x /system/bin/swapoff ]; then SWAPOFF=/system/bin/swapoff
    else SWAPOFF=/vendor/bin/swapoff; fi
    n=0
    while [ $n -lt 12 ] && grep -q zram0 /proc/swaps; do
        $SWAPOFF /dev/block/zram0 >>"$LOG" 2>&1 && break
        n=$((n+1))
        sleep 2
    done
    if grep -q zram0 /proc/swaps; then
        log "swapoff failed, leaving zram alone"
    else
        echo 1 > /sys/block/zram0/reset 2>>"$LOG"
        log "reset done"
    fi
    log "=== done (disabled) ==="
    exit 0
fi

ALGO=lz4kd
v=$(conf_get comp_algorithm)
[ -n "$v" ] && ALGO="$v"

cur=$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/block/zram0/comp_algorithm 2>/dev/null)
log "want=$ALGO have=$cur"

if [ "$cur" != "$ALGO" ]; then
    if grep -q zram0 /proc/swaps; then
        log "swap active, deferring algo switch to next boot"
    else
        for a in "$ALGO" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
            if echo "$a" > /sys/block/zram0/comp_algorithm 2>>"$LOG"; then
                log "switched to $a"
                break
            fi
        done
    fi
fi

log "=== done ==="
