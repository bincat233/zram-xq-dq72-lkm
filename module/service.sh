#!/system/bin/sh
while [ "$(cat /sys/block/zram0/disksize 2>/dev/null)" = "0" ] || [ -z "$(cat /sys/block/zram0/disksize 2>/dev/null)" ]; do
  sleep 2
done
swapoff /dev/block/zram0
SIZE=$(cat /sys/block/zram0/disksize)
echo 1 > /sys/block/zram0/reset
echo lz4kd > /sys/block/zram0/comp_algorithm
echo $SIZE > /sys/block/zram0/disksize
mkswap /dev/block/zram0
swapon /dev/block/zram0
