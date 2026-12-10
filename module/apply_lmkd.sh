#!/system/bin/sh
# apply_lmkd.sh —— lmkd（低内存杀进程守护）的模式与阈值配置入口。
#
# config.conf 键（全部留空 = 不干预）：
#   lmkd_use_psi             1 = PSI 模式，0 = minfree 阈值线模式
#   lmkd_psi_partial_stall_ms    partial 停顿判压阈值（ms），device_config 实时生效
#   lmkd_psi_complete_stall_ms   complete 停顿判压阈值（ms）
#   lmkd_swap_free_low_pct       swap 剩余百分比"耗尽"线（%）
#   lmkd_thrashing_limit         refault 抖动杀进程阈值
#
# 阈值走 persist.device_config.lmkd_native.*，lmkd 运行中监听，改了就生效。
# 模式切换走 ro.lmk.use_psi / ro.lmk.use_minfree_levels，lmkd 只在启动时读，
# 改完需要 ctl.restart lmkd（瞬时，不影响进程优先级状态）。
# ro.* 属性重启即丢，所以每次开机 service.sh 都会重新设置（auto）。

case "$0" in
    */*) M=${0%/*} ;;
    *)   M=$(cd "$(dirname "$(command -v "$0" 2>/dev/null || echo .)")" 2>/dev/null && pwd) ;;
esac
[ -d "$M" ] || M=.
LOG="$M/lmkd.log"
. "$M/lib.sh"


# device_config 阈值：config 键 -> 属性名尾段
thresholds() {
    echo "lmkd_psi_partial_stall_ms psi_partial_stall_ms"
    echo "lmkd_psi_complete_stall_ms psi_complete_stall_ms"
    echo "lmkd_swap_free_low_pct swap_free_low_percentage"
    echo "lmkd_thrashing_limit thrashing_limit"
}

apply_mode() {
    want=$(conf_get lmkd_use_psi)
    [ -n "$want" ] || return 0
    case "$want" in 0|1) ;; *) log "lmkd_use_psi 非法值 $want"; return 0 ;; esac

    cur_psi=$(getprop ro.lmk.use_psi)
    [ "$cur_psi" = "$want" ] && return 0

    log "switching mode: use_psi=$want (was ${cur_psi:-unset})"
    set_prop ro.lmk.use_psi "$want"
    if [ "$want" = "1" ]; then set_prop ro.lmk.use_minfree_levels 0
    else set_prop ro.lmk.use_minfree_levels 1; fi

    # ro.* 只在 lmkd 启动时读，必须重启才能换模式。
    # 放后台：等待 init 完成重启会让 WebUI 的 exec 回调丢失（页面卡"应用中"），
    # 而且重启成败不影响属性已写入的事实。
    setprop ctl.restart lmkd 2>>"$LOG" &
    log "lmkd restart issued"
    return 0
}

apply_thresholds() {
    while read -r key propname; do
        val=$(conf_get "$key")
        [ -n "$val" ] || continue
        cur=$(getprop "persist.device_config.lmkd_native.$propname")
        [ "$cur" = "$val" ] && continue
        set_prop "persist.device_config.lmkd_native.$propname" "$val" \
            && log "$propname=$val ok" || log "$propname=$val FAILED"
    done <<EOF
$(thresholds)
EOF
}

do_auto() {
    apply_mode
    apply_thresholds
}

# ---------- CLI ----------

usage() {
    cat <<'EOF'
用法: apply_lmkd.sh [auto | set k=v ... | status | -h]

  auto         按 config.conf 对齐 lmkd 状态（开机路径，service.sh 调用）
  set k=v ...  写配置并立即生效。键:
                 lmkd_use_psi (0/1)
                 lmkd_psi_partial_stall_ms
                 lmkd_psi_complete_stall_ms
                 lmkd_swap_free_low_pct
                 lmkd_thrashing_limit
  status       打印配置与当前实际属性值
  -h, --help   显示本帮助
EOF
}

KNOWN="lmkd_use_psi lmkd_psi_partial_stall_ms lmkd_psi_complete_stall_ms \
lmkd_swap_free_low_pct lmkd_thrashing_limit"

if [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    usage
    exit 0
fi

if [ "$1" = "status" ]; then
    echo "--- config.conf ---"
    for k in $KNOWN; do
        echo "$k = $(conf_get "$k")"
    done
    echo "--- 实际属性 ---"
    echo "ro.lmk.use_psi             = $(getprop ro.lmk.use_psi)（空=出厂默认）"
    echo "ro.lmk.use_minfree_levels  = $(getprop ro.lmk.use_minfree_levels)"
    while read -r key propname; do
        echo "lmkd_native.$propname = $(getprop "persist.device_config.lmkd_native.$propname")"
    done <<EOF
$(thresholds)
EOF
    exit 0
fi

if [ -z "$1" ] || [ "$1" = "auto" ]; then
    do_auto
    exit $?
fi

if [ "$1" != "set" ]; then
    usage
    exit 1
fi
shift

# 两趟：先全量校验再写，避免半截写入
for kv in "$@"; do
    case "$kv" in *=*) ;; *) echo "ERR:需要 k=v 形式，收到 $kv"; exit 1 ;; esac
    k=${kv%%=*}; v=${kv#*=}
    case " $KNOWN " in *" $k "*) ;; *) echo "ERR:未知配置项 $k"; exit 1 ;; esac
    case "$k" in
        lmkd_use_psi) case "$v" in 0|1|"") ;; *) echo "ERR:$k 只接受 0/1"; exit 1 ;; esac ;;
        *) case "$v" in ''|*[!0-9]*) echo "ERR:$k 只接受数字或空"; exit 1 ;; esac ;;
    esac
done
for kv in "$@"; do
    conf_set "${kv%%=*}" "${kv#*=}"
done

do_auto
echo "SAVED:lmkd"
exit 0
