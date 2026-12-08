#!/system/bin/sh
# 实时切换 zram 压缩算法：swapoff -> reset -> 写算法 -> 恢复大小 -> mkswap -> swapon
#
# 注意：
# - swapoff 在 swap 有数据时可能返回 "Interrupted system call"，需要重试
# - 切换期间没有 swap，内存紧张时可能触发 OOM
# - 会丢失当前 swap 中的所有数据
#
# 参考 Scene swap-controller 的两点做法：
#   1. 显式使用 /system/bin 下的 swapon/swapoff/mkswap（BusyBox 版 swapon 不支持 -p）
#   2. 写 comp_algorithm 失败时按回退链依次尝试

M=${0%/*}
LOG="$M/apply_algo.log"
log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

# BusyBox 的 swapon 不认 -p，必须用 toybox 的
if [ -x /system/bin/swapon ]; then
    SWAPON=/system/bin/swapon
    SWAPOFF=/system/bin/swapoff
    MKSWAP=/system/bin/mkswap
else
    SWAPON=/vendor/bin/swapon
    SWAPOFF=/vendor/bin/swapoff
    MKSWAP=/vendor/bin/mkswap
fi

ALGO="$1"
if [ -z "$ALGO" ]; then
    log "no algo given"
    echo "ERR:no-algo"
    exit 1
fi

log "=== switch to $ALGO ==="

SIZE=$(cat /sys/block/zram0/disksize 2>/dev/null)
[ -z "$SIZE" ] || [ "$SIZE" = "0" ] && SIZE=6442450944
log "size=$SIZE tool=$SWAPON"

# 1. swapoff（重试，因为可能有换出数据在内核处理中）
if grep -q zram0 /proc/swaps; then
    n=0
    while [ $n -lt 12 ]; do
        out=$($SWAPOFF /dev/block/zram0 2>&1)
        [ $? -eq 0 ] && { log "swapoff ok (try $((n+1)))"; break; }
        n=$((n+1))
        log "swapoff retry $n: $out"
        sleep 2
    done
    if grep -q zram0 /proc/swaps; then
        log "swapoff FAILED after $n tries"
        echo "ERR:swapoff-failed"
        exit 2
    fi
fi

# 2. reset
echo 1 > /sys/block/zram0/reset 2>>"$LOG"
log "reset done, disksize=$(cat /sys/block/zram0/disksize)"

# 3. 写算法，失败则按回退链依次尝试
#    先试用户选的，再试其他已注册的 lz4 家族，最后是内核自带算法
APPLIED=""
for alg in "$ALGO" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
    if echo "$alg" > /sys/block/zram0/comp_algorithm 2>>"$LOG"; then
        APPLIED="$alg"
        break
    fi
    log "algo $alg rejected"
done

if [ -z "$APPLIED" ]; then
    log "no algorithm could be applied"
    echo "ERR:algo-rejected"
    exit 3
fi
if [ "$APPLIED" != "$ALGO" ]; then
    log "fallback: wanted $ALGO, applied $APPLIED"
fi
log "algo set: $(cat /sys/block/zram0/comp_algorithm)"

# 4. 恢复大小
echo "$SIZE" > /sys/block/zram0/disksize 2>>"$LOG"

# 5. mkswap + swapon
$MKSWAP /dev/block/zram0 >>"$LOG" 2>&1
if $SWAPON /dev/block/zram0 -p 32758 >>"$LOG" 2>&1; then
    log "swapon ok"
else
    log "swapon FAILED"
    echo "ERR:swapon-failed"
    exit 4
fi

# 6. 把实际生效的算法写进模块配置，下次开机沿用
echo "$APPLIED" > "$M/comp_algorithm"

log "=== done: $APPLIED ==="
if [ "$APPLIED" = "$ALGO" ]; then
    echo "OK:$APPLIED"
else
    echo "OK_FALLBACK:$APPLIED"
fi
