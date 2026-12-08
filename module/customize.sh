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

# 配置文件：zip 里只有 config.conf.example 模板，安装时生成 config.conf。
# ksud 会先清空 $MODPATH 再解压，所以重装都以模板为准，改过的值请先自行备份。
cp -f "$MODPATH/config.conf.example" "$MODPATH/config.conf"

# 请求热安装：ksud 会把 staged 目录移到 /data/adb/modules 覆盖旧版，
# 并立即执行下面的脚本，不用重启。post-fs-data.sh 仍然等下次开机。
MODULE_HOT_INSTALL_REQUEST=true
MODULE_HOT_RUN_SCRIPT=hot_apply.sh
