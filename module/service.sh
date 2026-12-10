#!/system/bin/sh
# 兜底阶段，在系统 init.qcom.post_boot.sh 之后运行。
#
# 两件事：
#   1. zram_disabled=1 时，把系统刚建好的 zram 拆掉（系统看不懂"关闭"，
#      只会按 persist.sys.extramdisksize 建，所以只能在这里补救）
#   2. 如果 post-fs-data 阶段没能写入算法（zram 已初始化导致 -EBUSY），再试一次
#
# 不做多余的 mkswap/swapon —— 那些交给系统的 init.qcom.post_boot.sh。

MODDIR=${0%/*}
[ -d "$MODDIR" ] || MODDIR=.
M=$MODDIR
. "$M/lib.sh"
LOG="$MODDIR/service.log"
init_swap_tools

log "=== service start ==="

# --- 0. 探测开机脚本环境（决定容量管理与属性语义，详见 README 兼容范围） ---
boot_script=none
[ -f /vendor/bin/init.qcom.post_boot.sh ] && boot_script=qcom.post_boot
[ -f /vendor/bin/init.ramextend.sh ] && boot_script=ramextend
log "boot-script: $boot_script"

# --- 0b. 共存探测：Scene swap-controller 也是一套开机 zram 管理器 ---
if [ -d /data/adb/modules/scene_swap_controller ] && \
   [ ! -f /data/adb/modules/scene_swap_controller/disable ]; then
    log "WARN: scene_swap_controller 在装且启用，与本模块双重管理 zram，建议二选一"
fi

# --- 0a. swapfile 对齐（与 zram 互相独立，zram_disabled 时照常执行） ---
[ -f "$MODDIR/apply_swapfile.sh" ] && sh "$MODDIR/apply_swapfile.sh" auto 2>>"$LOG"

# --- 0b. lmkd 模式与阈值（设备配置实时生效，模式切换会重启 lmkd） ---
[ -f "$MODDIR/apply_lmkd.sh" ] && sh "$MODDIR/apply_lmkd.sh" auto 2>>"$LOG"

# --- 0c. 内存时序采集（monitor_capture=1 时启动后台循环，自带 pidfile 防重入） ---
[ -f "$MODDIR/monitor_daemon.sh" ] && sh "$MODDIR/monitor_daemon.sh" start 2>>"$LOG"

# --- 1. 关闭虚拟内存 ---
if [ "$(conf_get zram_disabled)" = "1" ]; then
    log "zram_disabled=1, tearing down zram"
    n=0
    while [ $n -lt 12 ] && grep -q zram0 /proc/swaps; do
        out=$($SWAPOFF /dev/block/zram0 2>&1)
        [ $? -eq 0 ] && { log "swapoff ok (try $((n+1)))"; break; }
        n=$((n+1))
        log "swapoff retry $n: $out"
        sleep 2
    done
    if grep -q zram0 /proc/swaps; then
        log "swapoff FAILED after $n tries, leaving zram alone"
    else
        echo 1 > /sys/block/zram0/reset 2>>"$LOG"
        log "reset done, disksize=$(cat /sys/block/zram0/disksize 2>/dev/null)"
    fi
    log "swaps: $(tr '\n' ' ' < /proc/swaps)"
    log "=== done (disabled) ==="
    exit 0
fi

# --- 2. 算法兜底 / fstab-zram 接管 ---
ALGO=lz4kd
v=$(conf_get comp_algorithm)
[ -n "$v" ] && ALGO="$v"

cur=$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/block/zram0/comp_algorithm 2>/dev/null)
log "want=$ALGO have=$cur"

if [ "$cur" = "$ALGO" ]; then
    log "algo already correct, nothing to do"
    log "swaps: $(tr '\n' ' ' < /proc/swaps)"
    exit 0
fi

# 算法不对：此时 zram 通常已初始化，直接写会被 -EBUSY 拒绝。
# 只有系统尚未启用 swap 时才安全地重建；swap 已在用就不动，避免丢数据。
if grep -q zram0 /proc/swaps; then
    # 例外：fs_mgr 接管（Lineage 等 fstab 建 zram 的 ROM，特征 prio ≤ 0）。
    # 它是一次性动作，接管后不会回来打架；重建后 swapfile 的 32700
    # 优先级关系也恢复正确（fstab zram 的 prio ≤ 0 会倒挂）。
    zram_prio=$(awk '$1=="/dev/block/zram0"{print $NF}' /proc/swaps)
    if [ "$boot_script" = "none" ] && [ -n "$zram_prio" ] && \
       [ "$zram_prio" -le 0 ] 2>/dev/null; then
        log "takeover: fs_mgr zram (prio=$zram_prio), rebuilding under our config"
        # 原大小（KB→MB，+1 向上取整）必须在 swapoff 前读
        fstab_size_mb=$(awk '$1=="/dev/block/zram0"{printf "%d", $3/1024+1}' /proc/swaps)
        n=0
        while [ $n -lt 12 ] && grep -q zram0 /proc/swaps; do
            $SWAPOFF /dev/block/zram0 >>"$LOG" 2>&1 && break
            n=$((n+1)); sleep 2
        done
        if grep -q zram0 /proc/swaps; then
            log "takeover: swapoff FAILED, leaving zram alone"
            exit 0
        fi
        SIZE=$(conf_get zram_size)
        if [ -z "$SIZE" ] || [ "$SIZE" = "0" ]; then
            # 未配置容量：保留 fstab 的 50%
            SIZE=$fstab_size_mb
        fi
        if [ -n "$SIZE" ] && [ "$SIZE" != "0" ] && [ "$SIZE" -le 24 ] 2>/dev/null; then
            echo 1 > /sys/block/zram0/reset 2>>"$LOG"
            for a in "$ALGO" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
                echo "$a" > /sys/block/zram0/comp_algorithm 2>>"$LOG" && break
            done
            echo "${SIZE}M" > /sys/block/zram0/disksize 2>>"$LOG"
            init_swap_tools
            $MKSWAP /dev/block/zram0 >>"$LOG" 2>&1
            $SWAPON /dev/block/zram0 -p 32758 >>"$LOG" 2>&1 \
                && log "takeover done: algo=$ALGO size=${SIZE}M prio=32758"
        fi
        log "swaps: $(tr '\n' ' ' < /proc/swaps)"
        exit 0
    fi
    log "algo mismatch but swap is active, leaving zram alone (reboot to apply)"
    exit 0
fi

SIZE=$(cat /sys/block/zram0/disksize 2>/dev/null)
log "rebuilding: size=$SIZE"
echo 1 > /sys/block/zram0/reset 2>>"$LOG"
for a in "$ALGO" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
    echo "$a" > /sys/block/zram0/comp_algorithm 2>>"$LOG" && break
done
[ -n "$SIZE" ] && [ "$SIZE" != "0" ] && echo "$SIZE" > /sys/block/zram0/disksize 2>>"$LOG"

# 重建后 swap 由系统负责；这里只在系统已经不再介入时补一次
if ! grep -q zram0 /proc/swaps; then
    if [ -x /system/bin/swapon ]; then SWAPON=/system/bin/swapon; MKSWAP=/system/bin/mkswap
    else SWAPON=/vendor/bin/swapon; MKSWAP=/vendor/bin/mkswap; fi
    $MKSWAP /dev/block/zram0 >>"$LOG" 2>&1
    $SWAPON /dev/block/zram0 -p 32758 >>"$LOG" 2>&1
fi

log "swaps: $(tr '\n' ' ' < /proc/swaps)"
log "=== done ==="
