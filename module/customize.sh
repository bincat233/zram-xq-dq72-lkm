#!/system/bin/sh
# KernelSU 模块安装钩子。
# ksud 已把 zip 解到 $MODPATH，这里不解压。

# 装好随附的 Sony Virtual RAM 设置应用
APK="$MODPATH/apk/virtualram.apk"
if [ -f "$APK" ]; then
    if ! pm list packages 2>/dev/null | grep -q 'jp.co.sony.mc.virtualram'; then
        pm install -r "$APK" >/dev/null 2>&1 \
            && ui_print "- Virtual RAM 设置应用已安装" \
            || ui_print "! Virtual RAM 应用安装失败（不影响本模块）"
    fi
fi

# 配置文件：zip 里只有 config.conf.example 模板。
# ksud 会先清空 $MODPATH 再解压，旧配置在 /data/adb/modules/<id>/config.conf。
# 升级时以模板为底、把旧值逐键覆盖回去：用户设置不丢，新版本新增的键也能拿到默认值。
OLD_CONF="/data/adb/modules/$(basename "$MODPATH")/config.conf"
NEW_CONF="$MODPATH/config.conf"
if [ -f "$OLD_CONF" ]; then
    cp -f "$MODPATH/config.conf.example" "$NEW_CONF"
    # 旧文件里每个非注释键：新文件有就替换，没有就追加
    while IFS= read -r line; do
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in *=*) ;; *) continue ;; esac
        k=${line%%=*}
        k=$(echo "$k" | tr -d ' \r')
        [ -n "$k" ] || continue
        v=${line#*=}
        # 只覆盖模板里存在的键：模板决定键集合，旧版已废弃的键随之丢弃
        if grep -q "^[[:space:]]*${k}[[:space:]]*=" "$NEW_CONF"; then
            _k="$k" _v="$v" awk '
                BEGIN { k = ENVIRON["_k"]; v = ENVIRON["_v"] }
                $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { print k "=" v; next }
                { print }
            ' "$NEW_CONF" > "$NEW_CONF.tmp" && mv -f "$NEW_CONF.tmp" "$NEW_CONF"
        fi
    done < "$OLD_CONF"
    ui_print "- 已保留原有配置（新增项使用模板默认值）"
else
    cp -f "$MODPATH/config.conf.example" "$NEW_CONF"
fi

# 请求热安装：ksud 会把 staged 目录移到 /data/adb/modules 覆盖旧版，
# 并立即执行下面的脚本，不用重启。post-fs-data.sh 仍然等下次开机。
MODULE_HOT_INSTALL_REQUEST=true
MODULE_HOT_RUN_SCRIPT=hot_apply.sh
