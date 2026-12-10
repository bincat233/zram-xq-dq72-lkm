#!/usr/bin/env bash
# 开发迭代工具：把 module/ 推到设备上的模块目录并修正权限。
# 用法: scripts/dev-push.sh [设备上的模块目录，默认 /data/adb/modules/zram_xq_dq72]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${1:-/data/adb/modules/zram_xq_dq72}"
TMP=/data/local/tmp/devpush

command -v adb >/dev/null || { echo "adb 不在 PATH" >&2; exit 1; }
adb devices | grep -qw device || { echo "没有已连接的 adb 设备" >&2; exit 1; }

adb shell "rm -rf $TMP && mkdir -p $TMP/webroot"
for f in "$ROOT"/module/*.sh "$ROOT"/module/config.conf.example "$ROOT"/module/module.prop; do
    adb push "$f" "$TMP/" >/dev/null
done

# WebUI 单文件化（与 build.sh 同一逻辑）：外部 js/css 在部分管理器的 WebView 里不可靠。
# 本地生成后整目录推上去。
STAGE_WEB="$(mktemp -d)/webroot"
mkdir -p "$STAGE_WEB"
python3 - "$ROOT/module/webroot" "$STAGE_WEB" <<'PYEOF'
import sys, pathlib
src, dst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
css = (src / 'style.css').read_text()
js = (src / 'common.js').read_text()
for page in src.glob('*.html'):
    s = page.read_text()
    s = s.replace('<link rel="stylesheet" href="style.css">',
                  '<style>\n' + css + '\n</style>')
    s = s.replace('<script src="common.js"></script>',
                  '<script>\n' + js + '\n</script>')
    (dst / page.name).write_text(s)
PYEOF
adb push "$STAGE_WEB"/. "$TMP/webroot/" >/dev/null
rm -rf "$(dirname "$STAGE_WEB")"

adb shell "su -c '
    cp $TMP/*.sh $TMP/config.conf.example $TMP/module.prop $DEST/ &&
    cp $TMP/webroot/* $DEST/webroot/ &&
    chmod 755 $DEST/*.sh $DEST/bin/* &&
    chmod 644 $DEST/config.conf.example $DEST/module.prop $DEST/webroot/* &&
    rm -rf $TMP &&
    ls -la $DEST | head -20'"

echo "dev push done -> $DEST"
