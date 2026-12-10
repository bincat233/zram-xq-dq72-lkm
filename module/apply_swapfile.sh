#!/system/bin/sh
# apply_swapfile.sh —— /data/swap.img 的创建与挂载入口。
#
# 与 zram 互相独立：swapfile 优先级默认低于 zram（32700 < 32758），
# 内核先用 zram，用完才轮到文件 swap。
#
# f2fs 上的推荐姿势（内核文档/邮件列表）：
#   create -> ioctl(F2FS_IOC_SET_PIN_FILE) -> fallocate（大小按 section 对齐）
# pin 过的文件不会被 GC 搬移，swapon 时直接通过对齐检查。
# 兜底：f2fs_io 不在（老包升级）时退回纯 fallocate，靠内核 5.14+ 的
# aligned-write 迁移保证 swapon 能过（首次慢，且文件可能被 GC 搬走）。
#
# 用法：
#   apply_swapfile.sh auto            开机路径：按 config.conf 对齐实际状态
#   apply_swapfile.sh --size <GB>     写 swapfile_size（0=删除文件，空=不管）
#   apply_swapfile.sh --on / --off    写 swapfile_enable（1/0）
#   apply_swapfile.sh --prio <N>      写 swapfile_prio
#   apply_swapfile.sh --live          写完配置后立即应用
#   apply_swapfile.sh --status        打印配置与实际状态
#
# 配置语义（swapfile_size / swapfile_enable / swapfile_prio）：
#   swapfile_size: 空=不干预  0=删除文件  N=确保文件存在且为 N GB
#   swapfile_enable: 空=不干预  1=确保 swapon  0=确保 swapoff
#   swapfile_prio: 空=32700
# enable=1 时文件缺失或大小不符会按 swapfile_size 先建好再挂。

case "$0" in
    */*) M=${0%/*} ;;
    *)   M=$(cd "$(dirname "$(command -v "$0" 2>/dev/null || echo .)")" 2>/dev/null && pwd) ;;
esac
[ -d "$M" ] || M=.
. "$M/lib.sh"
LOG="$M/apply_swapfile.log"
BIN="$M/bin/f2fs_io"

SWAPFILE=/data/swap.img
PRIO_DEFAULT=32700

# ksud 解压不保留执行位，zip 里的 755 到机器上会变 644，这里自愈
if [ -f "$BIN" ] && [ ! -x "$BIN" ]; then
    chmod 755 "$BIN" 2>>"$LOG"
fi

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

init_swap_tools

conf_get() {
    [ -f "$CONF" ] || return 1
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONF" \
        | tail -n 1 | tr -d ' \r'
}

# ---------- 状态查询 ----------

swap_active() { grep -q "^$SWAPFILE " /proc/swaps; }

# 当前文件字节数，文件不存在返回空
file_bytes() {
    [ -f "$SWAPFILE" ] || return 1
    stat -c %s "$SWAPFILE" 2>/dev/null || wc -c < "$SWAPFILE"
}

# ---------- 创建 / 删除 ----------

# GB -> 字节（向上取整到 2MB section 对齐）。Android sh 整数 32 位，
# 乘法走 awk 的双精度（同 apply_zram.sh 的做法）。
bytes_for_gb() {
    echo "$1" | awk '{ mb = $1 * 1024; mb = int((mb + 1) / 2) * 2; printf "%.0f", mb * 1048576 }'
}

# 确保文件存在且大小为 want 字节。不符则删了重建。
# 重建前调用方必须已 swapoff。返回 0 成功。
create_file() {
    _want=$1
    _have=$(file_bytes)
    if [ -n "$_have" ] && [ "$_have" = "$_want" ]; then
        return 0
    fi
    log "recreating $SWAPFILE: have=${_have:-none} want=$_want"
    rm -f "$SWAPFILE"
    # f2fs_io 打开的是已存在的文件，必须先 create
    : > "$SWAPFILE"

    if [ -x "$BIN" ]; then
        # touch -> pin -> fallocate 一个命令完成，正是内核要求的顺序。
        # 0 blocks moved 说明分配本身就是 section 对齐的，最理想。
        out=$("$BIN" pinfile set "$SWAPFILE" "$_want" 2>&1)
        if [ $? -ne 0 ]; then
            log "pinfile set failed: $out"
            rm -f "$SWAPFILE"
            return 1
        fi
        log "pinfile set: $out"
    else
        # 兜底：没有 f2fs_io 就只 fallocate，不 pin。
        log "f2fs_io missing, plain fallocate fallback"
        if ! fallocate -l "$_want" "$SWAPFILE" 2>>"$LOG"; then
            dd if=/dev/zero of="$SWAPFILE" bs=1048576 \
                count=$(( _want / 1048576 )) 2>>"$LOG"
        fi
    fi

    "$BIN" fsync "$SWAPFILE" >/dev/null 2>>"$LOG"
    chmod 664 "$SWAPFILE" 2>>"$LOG"
    return 0
}

# 删除：先 swapoff 再删文件。swapoff 失败绝不能删（文件还挂在内核里）。
remove_file() {
    if swap_active; then
        log "swapoff $SWAPFILE"
        $SWAPOFF "$SWAPFILE" >>"$LOG" 2>&1 || { log "swapoff failed, keep file"; return 1; }
    fi
    [ -f "$SWAPFILE" ] && rm -f "$SWAPFILE" && log "removed $SWAPFILE"
    return 0
}

# ---------- 挂载 / 卸载 ----------

swapon_file() {
    swap_active && return 0
    [ -f "$SWAPFILE" ] || { log "swapon: $SWAPFILE missing"; return 1; }

    prio=$(conf_get swapfile_prio)
    case "$prio" in ''|*[!0-9]*) prio=$PRIO_DEFAULT ;; esac

    # swap 元数据只写一次；重复 mkswap 无害但会丢 swap 数据（已 swapoff 才到这）
    $MKSWAP "$SWAPFILE" >>"$LOG" 2>&1
    if $SWAPON "$SWAPFILE" -p "$prio" >>"$LOG" 2>&1; then
        log "swapon ok (prio=$prio)"
        return 0
    fi
    log "swapon FAILED"
    return 1
}

swapoff_file() {
    swap_active || return 0
    $SWAPOFF "$SWAPFILE" >>"$LOG" 2>&1 && log "swapoff ok"
    return $?
}

# ---------- auto：开机对齐 ----------

do_auto() {
    sz=$(conf_get swapfile_size)
    en=$(conf_get swapfile_enable)

    # 0 = 删除文件（无论 enable 是什么，0 都表达"这个文件不要了"）
    if [ "$sz" = "0" ]; then
        remove_file
        return $?
    fi

    # 空 = 不干预，什么都不碰
    [ -n "$sz" ] || return 0

    # 启用：确保文件存在且大小对，再挂上
    if [ "$en" = "1" ]; then
        if swap_active; then
            # 已挂着：大小不符才重建（重建丢 swap 数据，仅配置变更时发生）
            _want=$(bytes_for_gb "$sz")
            _have=$(file_bytes)
            if [ -n "$_have" ] && [ "$_have" != "$_want" ]; then
                swapoff_file || return 1
                create_file "$_want" && swapon_file
            fi
            return 0
        fi
        create_file "$(bytes_for_gb "$sz")" && swapon_file
        return 0
    fi

    # 显式关闭（enable=0 或空）：文件保留，挂载拆掉
    swapoff_file
    return 0
}

# ---------- CLI ----------

usage() {
    cat <<'EOF'
用法: apply_swapfile.sh [选项]

选项:
  -s, --size <GB>   写 swapfile_size。0=删除文件，N=确保存在且 N GB
  -o, --on          写 swapfile_enable=1
      --off         写 swapfile_enable=0
  -p, --prio <N>    写 swapfile_prio（默认 32700，须低于 zram 的 32758）
  -l, --live        立即按新配置应用（改大小/删文件会丢 swap 数据）
      --status      打印配置与实际状态
  auto              开机路径：按 config.conf 对齐实际状态（不写配置）
  -h, --help        显示本帮助
EOF
}

SIZE=""
ON=""
PRIO=""
LIVE=0
ACTION=apply

while [ $# -gt 0 ]; do
    case "$1" in
        -s|--size) [ $# -ge 2 ] || { echo "ERR:--size 缺少参数"; exit 1; }
                   SIZE="$2"; shift 2 ;;
        -o|--on)   ON=1; shift ;;
        --off)     ON=0; shift ;;
        -p|--prio) [ $# -ge 2 ] || { echo "ERR:--prio 缺少参数"; exit 1; }
                   PRIO="$2"; shift 2 ;;
        -l|--live) LIVE=1; shift ;;
        --status)  ACTION=status; shift ;;
        auto)      ACTION=auto; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERR:未知参数 $1"; usage >&2; exit 1 ;;
    esac
done

if [ "$ACTION" = "status" ]; then
    echo "swapfile_size   : $(conf_get swapfile_size)（空=不干预）"
    echo "swapfile_enable : $(conf_get swapfile_enable)（空=不干预）"
    echo "swapfile_prio   : $(conf_get swapfile_prio || echo $PRIO_DEFAULT)"
    echo "file            : $(ls -l "$SWAPFILE" 2>/dev/null | awk '{print $5}') bytes"
    echo "pinned          : $("$BIN" pinfile get "$SWAPFILE" 2>/dev/null || echo unknown)"
    echo "active          : $(swap_active && echo yes || echo no)"
    grep "$SWAPFILE" /proc/swaps 2>/dev/null
    exit 0
fi

if [ "$ACTION" = "auto" ]; then
    do_auto
    exit $?
fi

# 校验
case "$SIZE" in
    ''|0) ;;
    *[!0-9]*) echo "ERR:非法大小 $SIZE（0 或正整数 GB）"; exit 1 ;;
esac
if [ -n "$PRIO" ]; then
    case "$PRIO" in
        *[!0-9]*) echo "ERR:非法优先级 $PRIO"; exit 1 ;;
    esac
fi

# 写配置
[ -n "$SIZE" ] && conf_set swapfile_size "$SIZE"
[ -n "$ON" ] && conf_set swapfile_enable "$ON"
[ -n "$PRIO" ] && conf_set swapfile_prio "$PRIO"

if [ "$LIVE" != "1" ]; then
    echo "SAVED:swapfile"
    exit 0
fi

# --live：按新配置立即应用（与 do_auto 同一套语义）
sz=$(conf_get swapfile_size)
en=$(conf_get swapfile_enable)

if [ "$sz" = "0" ]; then
    remove_file || { echo "ERR:swapoff-failed"; exit 2; }
    echo "OK_REMOVED"
    exit 0
fi

if [ -z "$sz" ]; then
    # 没配 size：只处理挂载开关（enable=1 但文件不存在时报错，无从建文件）
    if [ "$en" = "1" ]; then
        if swapon_file; then echo "OK:swap on"
        else echo "ERR:swapon-failed"; exit 4; fi
    else
        swapoff_file
        echo "OK:swap off"
    fi
    exit 0
fi

if [ "$en" = "1" ]; then
    _want=$(bytes_for_gb "$sz")
    if swap_active; then
        _have=$(file_bytes)
        if [ -n "$_have" ] && [ "$_have" != "$_want" ]; then
            swapoff_file || { echo "ERR:swapoff-failed"; exit 2; }
            create_file "$_want" || { echo "ERR:create-failed"; exit 3; }
            swapon_file || { echo "ERR:swapon-failed"; exit 4; }
        fi
    else
        create_file "$_want" || { echo "ERR:create-failed"; exit 3; }
        swapon_file || { echo "ERR:swapon-failed"; exit 4; }
    fi
    echo "OK:$sz GB active"
else
    swapoff_file
    [ -f "$SWAPFILE" ] && echo "OK:$sz GB file kept, swap off" \
                       || echo "OK:swap off (no file)"
fi
exit 0
