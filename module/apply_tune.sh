#!/system/bin/sh
# 应用 tune.conf 中保存的内核参数。开机由 post-fs-data.sh 调用，也可手动执行。

M=${0%/*}
CONF="$M/tune.conf"
LOG="$M/tune.log"
log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

[ -f "$CONF" ] || { log "no tune.conf"; exit 0; }

log "=== apply tune.conf ==="

while IFS='=' read -r key val; do
    [ -z "$key" ] && continue
    case "$key" in
        swappiness)              path=/proc/sys/vm/swappiness ;;
        min_free_kbytes)         path=/proc/sys/vm/min_free_kbytes ;;
        vfs_cache_pressure)      path=/proc/sys/vm/vfs_cache_pressure ;;
        dirty_ratio)             path=/proc/sys/vm/dirty_ratio ;;
        dirty_background_ratio)  path=/proc/sys/vm/dirty_background_ratio ;;
        min_ttl_ms)              path=/sys/kernel/mm/lru_gen/min_ttl_ms ;;
        lru_gen)                 path=/sys/kernel/mm/lru_gen/enabled
                                 [ "$val" = "1" ] && val=3 ;;
        zram_mem_limit)          path=/sys/block/zram0/mem_limit
                                 [ -n "$val" ] && val=$((val * 1024 * 1024)) ;;
        *) log "skip $key"; continue ;;
    esac
    if [ -w "$path" ]; then
        echo "$val" > "$path" 2>>"$LOG" && log "$key=$val ok" || log "$key=$val FAILED"
    else
        log "$key -> $path not writable"
    fi
done < "$CONF"

log "=== done ==="
