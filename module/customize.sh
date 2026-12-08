#!/system/bin/sh
# KernelSU 模块安装钩子：装好随附的 Sony Virtual RAM 设置应用。
# ksud 已把 zip 解到 $MODPATH，这里不再解压。

APK="$MODPATH/apk/virtualram.apk"
if [ -f "$APK" ]; then
    if ! pm list packages 2>/dev/null | grep -q 'jp.co.sony.mc.virtualram'; then
        pm install -r "$APK" >/dev/null 2>&1 \
            && ui_print "- Virtual RAM 设置应用已安装" \
            || ui_print "! Virtual RAM 应用安装失败（不影响本模块）"
    fi
fi

[ -f "$MODPATH/comp_algorithm" ] || echo lz4kd > "$MODPATH/comp_algorithm"
