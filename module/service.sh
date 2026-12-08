#!/system/bin/sh
# 兜底：如果 post-fs-data 阶段没能写入算法（zram 已初始化导致 -EBUSY），
# 在这里再试一次。
#
# 不做 swapoff / reset / mkswap / swapon —— 这些全部交给系统的
# init.qcom.post_boot.sh，重复做只会把系统刚建好的 swap 拆掉。

MODDIR=${0%/*}
LOG="$MODDIR/service.log"
log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

ALGO=lz4kd
if [ -f "$MODDIR/comp_algorithm" ]; then
    v=$(cat "$MODDIR/comp_algorithm" 2>/dev/null | tr -d ' \r\n')
    [ -n "$v" ] && ALGO="$v"
fi

cur=$(cat /sys/block/zram0/comp_algorithm 2>/dev/null | tr ' ' '\n' | grep '^\[' | tr -d '[]')
log "start: want=$ALGO have=$cur"

if [ "$cur" = "$ALGO" ]; then
    log "algo already correct, nothing to do"
    log "swaps: $(tr '\n' ' ' < /proc/swaps)"
    exit 0
fi

# 算法不对：此时 zram 通常已初始化，直接写会被 -EBUSY 拒绝。
# 只有系统尚未启用 swap 时才安全地重建；swap 已在用就不动，避免丢数据。
if grep -q zram0 /proc/swaps; then
    log "algo mismatch but swap is active, leaving zram alone (reboot to apply)"
    exit 0
fi

SIZE=$(cat /sys/block/zram0/disksize 2>/dev/null)
log "rebuilding: size=$SIZE"
echo 1 > /sys/block/zram0/reset 2>>"$LOG"
echo "$ALGO" > /sys/block/zram0/comp_algorithm 2>>"$LOG"
[ -n "$SIZE" ] && [ "$SIZE" != "0" ] && echo "$SIZE" > /sys/block/zram0/disksize 2>>"$LOG"

# 重建后 swap 由系统负责；这里只在系统已经不再介入时补一次
if ! grep -q zram0 /proc/swaps; then
    mkswap /dev/block/zram0 >>"$LOG" 2>&1
    swapon /dev/block/zram0 -p 32758 >>"$LOG" 2>&1
fi

log "swaps: $(tr '\n' ' ' < /proc/swaps)"
log "=== done ==="
