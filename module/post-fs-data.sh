#!/system/bin/sh
# 尽早加载算法模块并设好 comp_algorithm。
#
# 时序：post-fs-data 早于 init.qcom.post_boot.sh。那时 zram 还是未初始化状态
# （disksize=0），comp_algorithm 可以直接写，系统后面重建 zram 时会沿用这个算法。
#
# 这样我们就不需要碰 swap：disksize / mkswap / swapon 全部由系统脚本负责。
#
# 注意：若系统脚本在 zram 已经初始化之后才运行，写入 comp_algorithm 会返回
# -EBUSY，此时留给 service.sh 兜底。

MODDIR=${0%/*}

insmod "$MODDIR/ko/lz4k.ko" 2>/dev/null
insmod "$MODDIR/ko/lz4kd.ko" 2>/dev/null
insmod "$MODDIR/ko/lz4k_oplus.ko" 2>/dev/null

ALGO=lz4kd
if [ -f "$MODDIR/comp_algorithm" ]; then
    v=$(cat "$MODDIR/comp_algorithm" 2>/dev/null | tr -d ' \r\n')
    [ -n "$v" ] && ALGO="$v"
fi

# zram 尚未初始化时直接写入，不会影响任何 swap 状态。
# 失败时按回退链依次尝试（参考 Scene swap-controller）。
for a in "$ALGO" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
    echo "$a" > /sys/block/zram0/comp_algorithm 2>/dev/null && break
done

# 应用用户保存的调优参数（tune.conf）
[ -x "$MODDIR/apply_tune.sh" ] && sh "$MODDIR/apply_tune.sh" 2>/dev/null
