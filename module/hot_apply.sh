#!/system/bin/sh
# 热安装后立即执行：重新加载算法模块并按 comp_algorithm 切换。
#
# 注意：此时系统的 zram 通常已经初始化并启用了 swap，直接改会 -EBUSY。
# 所以这里只做两件安全的事：
#   1. 确保 .ko 已加载（新版本可能换了 ko）
#   2. 若当前算法与配置不同，记录到日志，提示重启生效
# 不做 swapoff/reset/mkswap/swapon —— 那些交给系统的 init 脚本。

MODDIR=${0%/*}
LOG="$MODDIR/hot_apply.log"
log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

log "=== hot apply ==="

for m in lz4k lz4kd lz4k_oplus; do
    if [ -f "$MODDIR/ko/$m.ko" ]; then
        insmod "$MODDIR/ko/$m.ko" 2>/dev/null
        log "insmod $m"
    fi
done

ALGO=lz4kd
if [ -f "$MODDIR/comp_algorithm" ]; then
    v=$(cat "$MODDIR/comp_algorithm" 2>/dev/null | tr -d ' \r\n')
    [ -n "$v" ] && ALGO="$v"
fi

cur=$(cat /sys/block/zram0/comp_algorithm 2>/dev/null | tr ' ' '\n' | grep '^\[' | tr -d '[]')
log "want=$ALGO have=$cur"

if [ "$cur" != "$ALGO" ]; then
    # 只有在 swap 未启用时才安全地切换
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
