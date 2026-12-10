#!/system/bin/sh
# 开机最早阶段：加载算法模块，按 config.conf 设定 comp_algorithm。
#
# 时序：post-fs-data 早于 init.qcom.post_boot.sh。那时 zram 还是未初始化状态
# （disksize=0），comp_algorithm 可以直接写，系统后面重建 zram 时会沿用这个算法。
#
# 这样我们就不需要碰 swap：disksize / mkswap / swapon 全部由系统脚本负责。
# 唯一的例外是 config.conf 里 zram_disabled=1（用户关闭虚拟内存），
# 那一步留给 service.sh —— 因为那时系统已经把 zram 建起来了。

MODDIR=${0%/*}
[ -d "$MODDIR" ] || MODDIR=.
M=$MODDIR
. "$M/lib.sh"

insmod "$MODDIR/ko/lz4k.ko" 2>/dev/null
insmod "$MODDIR/ko/lz4kd.ko" 2>/dev/null
insmod "$MODDIR/ko/lz4k_oplus.ko" 2>/dev/null

ALGO=lz4kd
v=$(conf_get comp_algorithm)
[ -n "$v" ] && ALGO="$v"

# zram 尚未初始化时直接写入，不会影响任何 swap 状态。
# 失败时按回退链依次尝试（参考 Scene swap-controller）。
for a in "$ALGO" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
    echo "$a" > /sys/block/zram0/comp_algorithm 2>/dev/null && break
done

# 把 zram_size 投递给系统，让开机脚本按它建 zram。
# 关闭状态（zram_disabled=1）系统看不懂，一律不写，留给 service.sh 处理。
# Android 17 移植包（Sun_Dream A17）的 init.ramextend.sh 优先读
# persist.vendor.ramextend.extramdisksize，空了才回退 persist.sys——两个都写，
# 避免 vendor 侧残留旧值导致容量改动失效。原生 Sony 包只认 sys 侧，多写无害。
SZ=$(conf_get zram_size)
DIS=$(conf_get zram_disabled)
if [ "$DIS" != "1" ] && [ -n "$SZ" ]; then
    setprop persist.sys.extramdisksize "$SZ"
    setprop persist.vendor.ramextend.extramdisksize "$SZ"
fi

# 应用用户保存的内核 VM 参数。
# 注意：ksud 解压出来的脚本是 644，没有执行位，所以不能用 -x 判断，
# 也不能直接执行，统一走 sh。
[ -f "$MODDIR/apply_tune.sh" ] && sh "$MODDIR/apply_tune.sh" 2>/dev/null
