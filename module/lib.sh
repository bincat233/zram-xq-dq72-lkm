# module/lib.sh —— 模块脚本公共函数库。
#
# 用法：脚本先探测模块目录到 $M（沿用各家现有的 case "$0" 兜底），然后：
#   . "$M/lib.sh"
# 本库提供：CONF、log()、conf_get()、conf_set()、init_swap_tools()、set_prop()。
# 需要写日志的脚本自行设置 LOG="$M/xxx.log"；log() 在 LOG 未设时丢弃输出。
# 本库不产生任何副作用，重复 source 无害。

CONF="$M/config.conf"

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "${LOG:-/dev/null}"; }

# 读配置项。config.conf 不存在或键不存在时返回空。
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

# 探测 toybox 的 swap 工具（BusyBox 的 swapon 不认 -p）。
# 设置全局 SWAPON / SWAPOFF / MKSWAP。
init_swap_tools() {
    if [ -x /system/bin/swapon ]; then
        SWAPON=/system/bin/swapon
        SWAPOFF=/system/bin/swapoff
        MKSWAP=/system/bin/mkswap
    else
        SWAPON=/vendor/bin/swapon
        SWAPOFF=/vendor/bin/swapoff
        MKSWAP=/vendor/bin/mkswap
    fi
}

# 设属性。ro.* 必须走 resetprop（KernelSU 自带）；调用前确认脚本有 root。
set_prop() {
    _rp=/data/adb/ksu/bin/resetprop
    if [ -x "$_rp" ]; then
        "$_rp" "$1" "$2" 2>&1
    else
        setprop "$1" "$2" 2>&1
    fi
}
