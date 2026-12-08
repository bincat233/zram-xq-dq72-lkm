#!/system/bin/sh
# WebUI 诊断：检查 WebUI 能否正常工作、exec 接口是否可用
# 用法：sh /data/adb/modules/zram_xq_dq72/diag.sh

MODDIR=${0%/*}
LOG="$MODDIR/webroot/diag.log"

: > "$LOG"
{
    echo "=== $(date) WebUI 诊断 ==="
    echo "--- 模块文件:"
    ls -la "$MODDIR" 2>&1
    echo "--- webroot:"
    ls -la "$MODDIR/webroot" 2>&1
    echo "--- index.html 大小:"
    wc -c "$MODDIR/webroot/index.html" 2>&1
    echo "--- index.html 是否引用 esm.sh:"
    grep -c "esm.sh" "$MODDIR/webroot/index.html" 2>&1
    echo "--- 网络连通性 (esm.sh):"
    ping -c 1 -W 2 esm.sh 2>&1 | tail -2
    echo "--- zram 状态:"
    echo "disksize=$(cat /sys/block/zram0/disksize 2>&1)"
    echo "algo=$(cat /sys/block/zram0/comp_algorithm 2>&1)"
    cat /proc/swaps 2>&1
    echo "--- config.conf:"
    cat "$MODDIR/config.conf" 2>&1
    echo "--- apply_zram.sh --show:"
    sh "$MODDIR/apply_zram.sh" --show 2>&1
    echo "--- 加载的 ko:"
    cat /proc/modules 2>&1 | grep -E "lz4k|842"
    echo "=== done ==="
} >> "$LOG" 2>&1

cat "$LOG"
