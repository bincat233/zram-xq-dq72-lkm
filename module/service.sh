#!/system/bin/sh
# 等系统把 zram 建好（init.qcom.post_boot.sh 会按 persist.sys.extramdisksize 重建），
# 再切到模块配置的算法。大小交给系统，本脚本只保证算法正确且 swap 已启用。

MODDIR=${0%/*}
ALGO_FILE="$MODDIR/comp_algorithm"
ALGO=lz4kd
if [ -f "$ALGO_FILE" ]; then
    v=$(cat "$ALGO_FILE" 2>/dev/null | tr -d ' \r\n')
    [ -n "$v" ] && ALGO="$v"
fi

# 等 zram disksize 就绪（最多 30 秒）
i=0
while :; do
    ds=$(cat /sys/block/zram0/disksize 2>/dev/null)
    [ -n "$ds" ] && [ "$ds" != "0" ] && break
    i=$((i + 1))
    [ $i -ge 30 ] && break
    sleep 1
done

# 算法不对就重建
cur=$(cat /sys/block/zram0/comp_algorithm 2>/dev/null | tr ' ' '\n' | grep '^\[' | tr -d '[]')
if [ "$cur" != "$ALGO" ]; then
    SIZE=$(cat /sys/block/zram0/disksize)
    swapoff /dev/block/zram0
    echo 1 > /sys/block/zram0/reset
    echo "$ALGO" > /sys/block/zram0/comp_algorithm
    echo "$SIZE" > /sys/block/zram0/disksize
    mkswap /dev/block/zram0
fi

# 无论上面走哪条路，最后都确保 swap 是启用的
if ! grep -q zram0 /proc/swaps; then
    swapon /dev/block/zram0 -p 32758
fi
