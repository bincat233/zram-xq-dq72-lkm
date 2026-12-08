#!/system/bin/sh
# apply_zram.sh —— 模块唯一的配置写入与 zram 重建入口。
#
# 三种用法：
#   1. CLI        : apply_zram.sh --algo lz4k --size 8 --live
#   2. WebUI      : 同样走 CLI，结果打到 stdout
#   3. 开机/热安装 : 由 post-fs-data.sh、service.sh 直接读 config.conf，不调用本脚本
#
# 设计要点：
#   - config.conf 是唯一权威。comp_algorithm / tune.conf 两个旧文件已合并进来。
#   - -1 只是 CLI 动词，解析完立刻变成 zram_disabled=1，绝不写进 config.conf，
#     也绝不写进 persist.sys.extramdisksize。
#   - persist.sys.extramdisksize 只投递系统看得懂的值（>=0）。关闭时不动它，
#     以免污染系统语义，也避免和索尼 Virtual RAM 应用打架。
#   - 切算法和改大小共用一次 swapoff -> reset -> ... -> swapon，
#     不必为了改两样东西 reset 两遍。

case "$0" in
    */*) M=${0%/*} ;;
    *)   M=$(cd "$(dirname "$(command -v "$0" 2>/dev/null || echo .)")" 2>/dev/null && pwd) ;;
esac
[ -d "$M" ] || M=.
CONF="$M/config.conf"
LOG="$M/apply_zram.log"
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

ZRAM=/sys/block/zram0
DEV=/dev/block/zram0
PRIO=32758

# 系统 init.qcom.post_boot.sh 的上限：zRamSizeMB > 24576 时钳到 24576
SIZE_MAX_GB=24

usage() {
    cat <<'EOF'
用法: apply_zram.sh [选项]

配置项写到 config.conf（模块目录下）。不加 --live 时只改配置，重启生效。

选项:
  -a, --algo <name>   设置压缩算法（lz4kd / lz4k / lz4k_oplus / lz4 / lzo-rle / lzo / zstd）
  -s, --size <GB>     设置 zram 大小
                        -1    关闭虚拟内存（记 zram_disabled=1，保留当前容量，
                              之后 --enable 会恢复这个容量）
                         0    系统默认，即 RAM 的一半
                        2-24  指定的 GB 数（超过 24 按 24 处理）
  -d, --disable       关闭虚拟内存，等同 --size -1
  -e, --enable        打开虚拟内存，恢复关闭前记下的容量
  -l, --live          立即生效（会 swapoff 并 reset，当前 swap 数据全部丢失）
  -n, --no-live       只写配置，不立即生效（默认行为）
  -c, --show          打印当前配置
  -t, --set K=V ...   直接写任意配置项（可多次），例如 -t swappiness=80
                        只接受 config.conf 里认识的键，值为空表示清空该项
  -h, --help          显示本帮助

示例:
  apply_zram.sh -a lz4k -l              只切算法，沿用当前大小，立即生效
  apply_zram.sh -s 8 -l                 只改大小到 8GB，立即生效
  apply_zram.sh -a lz4kd -s 8 -l        两样一起改，只 reset 一次
  apply_zram.sh -s -1 -l                关闭虚拟内存
  apply_zram.sh -s 8                    只写配置，下次开机生效

注意:
  改算法和改大小都会清空当前 swap 中的数据，期间内存紧张可能触发 OOM。
EOF
}

# ---------- 配置读写 ----------

# 读配置项。config.conf 不存在时返回空。
conf_get() {
    [ -f "$CONF" ] || return 1
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONF" \
        | tail -n 1 | tr -d ' \r'
}

# 写配置项：已有则替换，没有则追加。值为空字符串时保留键（表示不干预）。
conf_set() {
    _k=$1; _v=$2
    [ -f "$CONF" ] || : > "$CONF"
    if grep -q "^[[:space:]]*${_k}[[:space:]]*=" "$CONF" 2>/dev/null; then
        _tmp="$CONF.tmp.$$"
        _k="$_k" _v="$_v" awk '
            BEGIN { k = ENVIRON["_k"]; v = ENVIRON["_v"]; done = 0 }
            $0 ~ "^[[:space:]]*" k "[[:space:]]*=" && !done {
                print k "=" v; done = 1; next
            }
            { print }
            END { if (!done) print k "=" v }
        ' "$CONF" > "$_tmp" && mv -f "$_tmp" "$CONF"
    else
        printf '%s=%s\n' "$_k" "$_v" >> "$CONF"
    fi
}

show_conf() {
    echo "--- config.conf ($CONF) ---"
    if [ -f "$CONF" ]; then
        grep -v '^[[:space:]]*#' "$CONF" | grep -v '^[[:space:]]*$'
    else
        echo "(不存在)"
    fi
    echo "--- 当前实际 ---"
    echo "algo     : $(sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$ZRAM/comp_algorithm" 2>/dev/null)"
    echo "disksize : $(cat "$ZRAM/disksize" 2>/dev/null) bytes"
    echo "swaps    : $(grep zram0 /proc/swaps 2>/dev/null || echo '(未启用)')"
    echo "extradisk: $(getprop persist.sys.extramdisksize)"
}

# ---------- 参数校验 ----------

# 返回 0 表示合法。GB 必须是整数且 >= -1；超过上限钳到 SIZE_MAX_GB。
check_size() {
    case "$1" in
        ''|*[!0-9-]*) return 1 ;;   # 含非数字
        -)            return 1 ;;
        *-*)          [ "$1" = "-1" ] || return 1 ;;  # 只允许 -1 这一个负数
    esac
    [ "$1" -ge -1 ] || return 1
    return 0
}

# ---------- zram 重建 ----------

do_swapoff() {
    grep -q zram0 /proc/swaps || return 0
    n=0
    while [ $n -lt 12 ]; do
        out=$($SWAPOFF "$DEV" 2>&1)
        [ $? -eq 0 ] && { log "swapoff ok (try $((n+1)))"; return 0; }
        n=$((n+1))
        log "swapoff retry $n: $out"
        sleep 2
    done
    return 1
}

# 关闭虚拟内存：swapoff 后 reset，不写 disksize、不 mkswap、不 swapon。
do_disable() {
    log "=== disable zram ==="
    do_swapoff || { log "swapoff failed"; echo "ERR:swapoff-failed"; return 2; }
    echo 1 > "$ZRAM/reset" 2>>"$LOG"
    log "reset done, disksize=$(cat "$ZRAM/disksize" 2>/dev/null)"
    echo "OK_DISABLED"
    return 0
}

# 应用算法与大小。ALGO 为空表示不改算法；GB 为空表示沿用当前 disksize。
#
# 注意：Android 的 sh 整数是 32 位有符号（上限 2147483647），
# 4096*1024*1024 会溢出成 0、6442450944 会变成 -2147483648。
# 所以这里只做 MB 级的小乘法，转字节一律用字符串拼接。
# MB -> 字节。Android sh 的整数是 32 位（上限 2147483647），
# 4096*1048576 这类乘法的中间结果会溢出，所以交给 awk：
# awk 用双精度浮点，53 位有效位足够精确表示任何 zram 尺寸。
mb_to_bytes() {
    echo "$1" | awk '{ printf "%.0f", $1 * 1048576 }'
}

do_apply() {
    _algo=$1; _gb=$2

    log "=== apply algo=$_algo size=$_gb ==="

    # 记下当前尺寸。改大小时用新值，否则沿用。
    # cur 可能是 6442450944 这种超过 32 位的数，不能用 -gt 比较。
    cur=$(cat "$ZRAM/disksize" 2>/dev/null)
    case "$cur" in ''|*[!0-9]*) cur=0 ;; esac

    if [ -z "$_gb" ]; then
        # 没给大小就沿用当前 disksize；当前为 0 说明还没初始化，退回系统默认
        if [ -n "$cur" ] && [ "$cur" != "0" ]; then
            want=$cur
            log "keep current size, want=$want"
        else
            _gb=0
        fi
    fi

    if [ -n "$_gb" ]; then
        if [ "$_gb" = "0" ]; then
            # 系统默认：RAM/2，与 init.qcom.post_boot.sh 的算法保持一致
            mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
            ram_gb=$(( mem_kb / 1048576 + 1 ))
            want_mb=$(( ram_gb * 1024 / 2 ))
        else
            want_mb=$(( _gb * 1024 ))
        fi

        if [ "$want_mb" -gt $(( SIZE_MAX_GB * 1024 )) ]; then
            log "size $want_mb MB exceeds max, clamping to $SIZE_MAX_GB GB"
            want_mb=$(( SIZE_MAX_GB * 1024 ))
        fi
        want=$(mb_to_bytes "$want_mb")
        log "computed want_mb=$want_mb want=$want"
    fi

    do_swapoff || { log "swapoff failed"; echo "ERR:swapoff-failed"; return 2; }

    echo 1 > "$ZRAM/reset" 2>>"$LOG"
    log "reset done, disksize=$(cat "$ZRAM/disksize" 2>/dev/null)"

    # 写算法。失败按回退链依次尝试：先用户选的，再同族，最后内核自带。
    if [ -n "$_algo" ]; then
        APPLIED=""
        for a in "$_algo" lz4kd lz4k lz4k_oplus lz4 zstd lzo-rle lzo; do
            if echo "$a" > "$ZRAM/comp_algorithm" 2>>"$LOG"; then
                APPLIED="$a"
                break
            fi
            log "algo $a rejected"
        done
        if [ -z "$APPLIED" ]; then
            log "no algorithm could be applied"
            echo "ERR:algo-rejected"
            return 3
        fi
        [ "$APPLIED" != "$_algo" ] && log "fallback: wanted $_algo, applied $APPLIED"
        algo_now="$APPLIED"
    else
        algo_now=$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$ZRAM/comp_algorithm" 2>/dev/null)
    fi
    log "algo set: $algo_now"

    # want 是十进制字符串（可能超过 32 位），不能用 -le 比较，
    # 只判断它是否为空或全零。
    case "$want" in
        ''|0|000*) log "want size is empty or 0, not creating swap"
                   echo "ERR:zero-size"; return 5 ;;
    esac

    echo "$want" > "$ZRAM/disksize" 2>>"$LOG"
    log "disksize=$want"

    $MKSWAP "$DEV" >>"$LOG" 2>&1
    if $SWAPON "$DEV" -p $PRIO >>"$LOG" 2>&1; then
        log "swapon ok"
    else
        log "swapon FAILED"
        echo "ERR:swapon-failed"
        return 4
    fi

    if [ -n "$_algo" ] && [ "$APPLIED" = "$_algo" ]; then
        echo "OK:$algo_now:$want"
    elif [ -n "$_algo" ]; then
        echo "OK_FALLBACK:$algo_now:$want"
    else
        echo "OK_KEEP:$algo_now:$want"
    fi
    return 0
}

# ---------- 主流程 ----------

ALGO=""
SIZE=""
SIZE_SET=0
DISABLE=""
LIVE=0
ACTION=apply
SETS=""

# config.conf 里允许出现的键。--set 只认这些，避免写进垃圾。
KNOWN_KEYS="comp_algorithm zram_size zram_disabled zram_size_choices swappiness \
min_free_kbytes vfs_cache_pressure dirty_ratio dirty_background_ratio lru_gen \
min_ttl_ms zram_mem_limit"

while [ $# -gt 0 ]; do
    case "$1" in
        -a|--algo)   [ $# -ge 2 ] || { echo "ERR:--algo 缺少参数"; exit 1; }
                     ALGO="$2"; shift 2 ;;
        -s|--size)   [ $# -ge 2 ] || { echo "ERR:--size 缺少参数"; exit 1; }
                     SIZE="$2"; SIZE_SET=1; shift 2 ;;
        -d|--disable) DISABLE=1; SIZE_SET=1; shift ;;
        -e|--enable)  DISABLE=0; SIZE_SET=1; shift ;;
        -t|--set)    [ $# -ge 2 ] || { echo "ERR:--set 缺少参数"; exit 1; }
                     SETS="$SETS $2"; shift 2 ;;
        -l|--live)    LIVE=1; shift ;;
        -n|--no-live) LIVE=0; shift ;;
        -c|--show)    ACTION=show; shift ;;
        -h|--help)    usage; exit 0 ;;
        *)            echo "ERR:未知参数 $1"; usage >&2; exit 1 ;;
    esac
done

if [ "$ACTION" = "show" ]; then
    show_conf
    exit 0
fi

if [ -n "$ALGO" ]; then
    case "$ALGO" in
        *[!a-zA-Z0-9_+-]*) echo "ERR:算法名含非法字符"; exit 1 ;;
    esac
fi

if [ -n "$SIZE" ]; then
    check_size "$SIZE" || { echo "ERR:非法大小 $SIZE（允许 -1, 0, 2-24）"; exit 1; }
    # -1 只在 CLI 存在，解析完立刻转成 zram_disabled=1，不落盘
    if [ "$SIZE" = "-1" ]; then
        DISABLE=1
        SIZE=""
    elif [ "$SIZE" -gt "$SIZE_MAX_GB" ]; then
        # 与 do_apply 的钳位保持一致，免得配置里存 99 而实际是 24
        echo "WARN:大小 $SIZE GB 超过上限，按 $SIZE_MAX_GB GB 处理" >&2
        SIZE=$SIZE_MAX_GB
    fi
fi

# --- --set 批量写配置项（供 tune.html 使用，避免 WebUI 自己拼 shell）---
# 两趟：先全部校验，通过后才写盘。否则"合法项 + 非法项"会把前半截写进去。
if [ -n "$SETS" ]; then
    # --set 只管持久化，不碰 zram。和 --live / --algo / --size 混用会让人
    # 误以为 VM 参数也能立即生效，直接拒绝。
    if [ "$LIVE" = "1" ] || [ -n "$ALGO" ] || [ -n "$SIZE" ] || [ -n "$DISABLE" ]; then
        echo "ERR:--set 不能与 --live / --algo / --size / --disable 混用"
        exit 1
    fi

    # 第一趟：校验
    for kv in $SETS; do
        k=${kv%%=*}
        v=${kv#*=}
        case "$kv" in
            *=*) ;;
            *) echo "ERR:--set 需要 K=V 形式，收到 $kv"; exit 1 ;;
        esac
        case " $KNOWN_KEYS " in
            *" $k "*) ;;
            *) echo "ERR:未知配置项 $k"; exit 1 ;;
        esac
        case "$k" in
            comp_algorithm|zram_size|zram_disabled)
                echo "ERR:$k 请用 --algo / --size / --disable"
                exit 1 ;;
        esac
        # 值只允许字母数字和 . _ - ，其余一律拒绝，避免写坏配置文件。
        # zram_size_choices 是逗号分隔的列表，额外放行逗号。
        case "$k" in
            zram_size_choices)
                case "$v" in
                    *[!0-9,]*) echo "ERR:$k 只能包含数字和逗号：$v"; exit 1 ;;
                esac ;;
            *)
                case "$v" in
                    *[!0-9A-Za-z_.-]*) echo "ERR:$k 的值含非法字符：$v"; exit 1 ;;
                esac ;;
        esac
    done

    # 第二趟：写入
    for kv in $SETS; do
        conf_set "${kv%%=*}" "${kv#*=}"
    done

    # 回读确认确实写进去了
    for kv in $SETS; do
        k=${kv%%=*}; v=${kv#*=}
        got=$(conf_get "$k")
        [ "$got" = "$v" ] || { echo "ERR:$k 写入后回读不一致（$got）"; exit 1; }
    done

    echo "SAVED:set"
    exit 0
fi

# --- 写配置 ---
# zram_size 和 zram_disabled 互相独立：
#   zram_size 是"记忆的容量"，关闭时也保留，重新打开时直接恢复。
#   zram_disabled 只表达"开/关"。
[ "$DISABLE" = "1" ] && conf_set zram_disabled 1
[ "$DISABLE" = "0" ] && conf_set zram_disabled 0
[ -n "$ALGO" ] && conf_set comp_algorithm "$ALGO"
if [ -n "$SIZE" ]; then
    conf_set zram_size "$SIZE"
    conf_set zram_disabled 0 && DISABLE=0
fi

# --- 打开时恢复记忆的容量 ---
# --enable 没带 --size 时，用 config.conf 里记着的 zram_size。
if [ "$DISABLE" = "0" ] && [ -z "$SIZE" ]; then
    SIZE=$(conf_get zram_size)
fi

# --- 投递到系统属性：只写系统看得懂的值 ---
# 关闭状态系统看不懂（它把 <=0 当默认），所以关闭时不动属性，避免污染语义。
# 索尼 Virtual RAM 应用读的正是这个键，写对了它就能同步显示。
if [ "$DISABLE" != "1" ] && [ -n "$SIZE" ]; then
    setprop persist.sys.extramdisksize "$SIZE"
fi

# --- 立即生效 ---
if [ "$LIVE" = "1" ]; then
    if [ "$DISABLE" = "1" ]; then
        do_disable
        rc=$?
    else
        out=$(do_apply "$ALGO" "$SIZE")
        rc=$?
        echo "$out"
        # 算法回退成功时，把实际生效的算法写回配置，
        # 否则下次开机还会再试一遍那个不可用的名字。
        case "$out" in
            OK_FALLBACK:*)
                real=$(echo "$out" | cut -d: -f2)
                [ -n "$real" ] && [ -n "$ALGO" ] && conf_set comp_algorithm "$real"
                ;;
            OK_KEEP:*)
                # 只改大小没动算法，确认配置里的算法确实生效了
                real=$(echo "$out" | cut -d: -f2)
                cfg=$(conf_get comp_algorithm)
                if [ -n "$real" ] && [ "$real" != "$cfg" ]; then
                    conf_set comp_algorithm "$real"
                fi
                ;;
        esac
    fi
    exit $rc
fi

if [ "$DISABLE" = "1" ]; then
    echo "SAVED:disabled"
else
    echo "SAVED:${ALGO:-keep}:${SIZE:-keep}"
fi
exit 0
