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

# 配置文件：升级时保留用户已有的 config.conf。
# zip 里带的是 config.conf.example（默认模板），config.conf 本身从不打包，
# 这样升级解压不会覆盖用户的配置。
OLD_CONF="/data/adb/modules/zram_xq_dq72/config.conf"
if [ -f "$OLD_CONF" ]; then
    cp -f "$OLD_CONF" "$MODPATH/config.conf"
    ui_print "- 已保留现有配置"
elif [ -f "$MODPATH/config.conf" ]; then
    :   # 热安装时 $MODPATH 可能已就位
else
    cp -f "$MODPATH/config.conf.example" "$MODPATH/config.conf" \
        && ui_print "- 已写入默认配置"
fi
[ -f "$MODPATH/config.conf" ] || : > "$MODPATH/config.conf"

# 请求热安装：ksud 会把 staged 目录移到 /data/adb/modules 覆盖旧版，
# 并立即执行下面的脚本，不用重启。post-fs-data.sh 仍然等下次开机。
MODULE_HOT_INSTALL_REQUEST=true
MODULE_HOT_RUN_SCRIPT=hot_apply.sh
