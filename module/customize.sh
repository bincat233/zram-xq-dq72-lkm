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

[ -f "$MODPATH/comp_algorithm" ] || echo lz4kd > "$MODPATH/comp_algorithm"

# 请求热安装：ksud 会把 staged 目录移到 /data/adb/modules 覆盖旧版，
# 并立即执行下面的脚本，不用重启。post-fs-data.sh 仍然等下次开机。
MODULE_HOT_INSTALL_REQUEST=true
MODULE_HOT_RUN_SCRIPT=hot_apply.sh
