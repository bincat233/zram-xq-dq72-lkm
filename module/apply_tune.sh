#!/system/bin/sh
# 应用 config.conf 中保存的内核 VM 参数。
# 开机由 post-fs-data.sh 调用，也可手动执行（WebUI 的"内存调优"页）。
#
# 只管内核 VM 参数，不碰 zram 的算法和大小 —— 那些归 apply_zram.sh。

M=${0%/*}
[ -d "$M" ] || M=.
. "$M/lib.sh"
LOG="$M/tune.log"

[ -f "$CONF" ] || { log "no config.conf"; exit 0; }

log "=== apply tune ==="

# 只处理内核 VM 参数；comp_algorithm / zram_size / zram_disabled 跳过
while IFS='=' read -r key val; do
    [ -z "$key" ] && continue
    case "$key" in
        '#'*) continue ;;
        comp_algorithm|zram_size|zram_disabled) continue ;;
        lmkd_*) continue ;;   # 归 apply_lmkd.sh
        swappiness)              path=/proc/sys/vm/swappiness ;;
        min_free_kbytes)         path=/proc/sys/vm/min_free_kbytes ;;
        vfs_cache_pressure)      path=/proc/sys/vm/vfs_cache_pressure ;;
        dirty_ratio)             path=/proc/sys/vm/dirty_ratio ;;
        dirty_background_ratio)  path=/proc/sys/vm/dirty_background_ratio ;;
        min_ttl_ms)              path=/sys/kernel/mm/lru_gen/min_ttl_ms ;;
        lru_gen)                 path=/sys/kernel/mm/lru_gen/enabled
                                 [ "$val" = "1" ] && val=3 ;;
        zram_mem_limit)          path=/sys/block/zram0/mem_limit
                                 # Android sh 整数只有 32 位，MB 转字节必须用 awk
                                 [ -n "$val" ] && val=$(echo "$val" \
                                     | awk '{ printf "%.0f", $1 * 1048576 }') ;;
        *) log "skip $key"; continue ;;
    esac
    [ -z "$val" ] && { log "$key empty, skip"; continue; }
    if [ -w "$path" ]; then
        echo "$val" > "$path" 2>>"$LOG" && log "$key=$val ok" || log "$key=$val FAILED"
    else
        log "$key -> $path not writable"
    fi
done < "$CONF"

log "=== done ==="
