#!/usr/bin/env bash
# 拉上游 zram-lkm，只编需要的算法，装进本项目的模块骨架，打成 KSU 模块 zip。
#
# 用法:
#   ./build.sh                     # android13-5.15（默认，XQ-DQ72 用）
#   ./build.sh android14-6.1       # 别的 KMI
#
# 前置: docker 或 podman。
#
# 为什么用 DDK 镜像而不是完整编译内核：
#   ghcr.io/ylarod/ddk-min 里带着该 KMI 的 vmlinux + Module.symvers + 头文件 +
#   clang 工具链，内核树在 /opt/ddk/kdir/<KMI>。编外挂模块只要
#   make -C /opt/ddk/kdir/<KMI> M=<模块目录>。
#   上游 zram-lkm 的 CI 就是这么编的。
#   同一 KMI 的导出符号由 GKI ABI 冻结，所以编出来的 .ko 能加载进同一 KMI 的
#   任何厂商内核（实测 Sony Xperia 1 V 5.15.189-android13-8 可以）。
set -euo pipefail

KMI="${1:-android13-5.15}"
DDK_TAG="${DDK_TAG:-20260828}"
UPSTREAM="${UPSTREAM:-https://github.com/misaka5202/zram-lkm.git}"
UPSTREAM_REF="${UPSTREAM_REF:-main}"

# 只编这三个。zram_list / 842 / lz4hc 在 CONFIG_CFI_CLANG=y 的内核上会内核 panic：
# 它们经 kprobe 解析 kallsyms_lookup_name，CFI 校验间接调用目标时直接崩。
MODULES=(lz4k lz4kd lz4k_oplus)

ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$ROOT/.work"
SRC="$WORK/zram-lkm"
OUT="$ROOT/dist"

mkdir -p "$WORK" "$OUT"

# ---------------------------------------------------------------- 拉上游 ---
if [ -d "$SRC/.git" ]; then
    git -C "$SRC" fetch -q --depth 1 origin "$UPSTREAM_REF"
    git -C "$SRC" checkout -q FETCH_HEAD
else
    git clone -q --depth 1 --branch "$UPSTREAM_REF" "$UPSTREAM" "$SRC"
fi
SHA="$(git -C "$SRC" rev-parse --short HEAD)"
echo "upstream $UPSTREAM_REF @ $SHA"

# 配置键登记校验：漏一边直接构建失败
bash "$ROOT/scripts/check-keys.sh"

# ------------------------------------------- 补 lz4k_oplus 的编译告警选项 ---
# 上游没给 lz4k_oplus 加 -Wno-declaration-after-statement，内核以 -Werror 编译会
# 失败，所以官方 release 里没有这个模块（build_modules.sh 单模块失败只记 warning）。
PATCH="$ROOT/patch/lz4k_oplus-build-flag.patch"
if git -C "$SRC" apply --reverse --check "$PATCH" 2>/dev/null; then
    echo "patch already applied"
elif git -C "$SRC" apply "$PATCH" 2>/dev/null; then
    echo "patched lz4k_oplus build flag"
else
    echo "WARN: patch did not apply; lz4k_oplus may fail to build" >&2
fi

# --------------------------------------------------- 编 f2fs_io（swapfile 用）---
# 模块创建 /data/swap.img 时需要 f2fs_io 做 pin + fallocate（内核推荐的
# f2fs swapfile 姿势）。上游只发源码，这里固定 commit 静态编一个 aarch64 二进制。
# GitHub runner 和本机都靠 NDK 的 clang；找不到就报错（swapfile 功能缺它不可）。
F2FS_TOOLS_REF="${F2FS_TOOLS_REF:-a8102890b2581b6b4bb47e1df25a413e9d4788bd}"
F2FS_SRC="$WORK/f2fs-tools"

if [ -d "$F2FS_SRC/.git" ]; then
    git -C "$F2FS_SRC" fetch -q --depth 1 origin "$F2FS_TOOLS_REF"
    git -C "$F2FS_SRC" checkout -q FETCH_HEAD
else
    git clone -q https://git.kernel.org/pub/scm/linux/kernel/git/jaegeuk/f2fs-tools.git "$F2FS_SRC"
    git -C "$F2FS_SRC" fetch -q --depth 1 origin "$F2FS_TOOLS_REF"
    git -C "$F2FS_SRC" checkout -q FETCH_HEAD
fi

echo "building f2fs_io @ $(git -C "$F2FS_SRC" rev-parse --short HEAD)"
F2FS_CC=""
for ndk in "${ANDROID_NDK_LATEST_HOME:-}" "${ANDROID_NDK_HOME:-}" \
           "$HOME/Android/Sdk/ndk/"*; do
    cc="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android35-clang"
    [ -x "$cc" ] && { F2FS_CC="$cc"; break; }
done
[ -n "$F2FS_CC" ] || { echo "abort: NDK clang not found for f2fs_io" >&2; exit 1; }

# -O2 -static：模块目录在 /data/adb 下，不能依赖任何动态库。
# -D 文件偏移 64 位：swapfile 可能超过 2GB。
"$F2FS_CC" -O2 -static -D_FILE_OFFSET_BITS=64 \
    -I"$F2FS_SRC/include" \
    -o "$OUT/f2fs_io-aarch64" \
    "$F2FS_SRC/tools/f2fs_io/f2fs_io.c"
strip_bin="$(dirname "$F2FS_CC")/llvm-strip"
[ -x "$strip_bin" ] && "$strip_bin" "$OUT/f2fs_io-aarch64"

# --------------------------------------------------------------- 编译 ---
ENGINE="$(command -v docker || command -v podman)"
IMAGE="ghcr.io/ylarod/ddk-min:${KMI}-${DDK_TAG}"

# --rm 在 docker 和 podman 上都认；--replace 只有 podman 有（同名容器自动替换）。
# 优先用 --rm，本地环境拦截时脚本里没有其它写法需要它，CI 走 docker 也不会出问题。
echo "building in $IMAGE"

"$ENGINE" run --rm \
    -v "$SRC:/src" \
    -v "$OUT:/out" \
    -e "KMI=$KMI" \
    -e "MODS=${MODULES[*]}" \
    "$IMAGE" \
    bash -c '
set -e
KDIR="/opt/ddk/kdir/$KMI"
if [ ! -d "$KDIR" ]; then
    echo "no ddk tree at $KDIR" >&2
    ls /opt/ddk/kdir >&2 || true
    exit 1
fi
echo "kernel tree: $KDIR"
for m in $MODS; do
    echo "=== $m"
    make -s -C "$KDIR" M="/src/extra/$m" modules >/dev/null
    cp "/src/extra/$m/$m.ko" "/out/$m-$KMI.ko"
done
'

# --------------------------------------------------------------- 打包 ---
# 每次都从空目录开始。之前用 trash-put 清理，它失败时旧文件会残留进 zip
# （曾经把已删除的 comp_algorithm / apply_algo.sh 打进去）。
STAGE="$WORK/stage"
if [ -d "$STAGE" ]; then
    mv "$STAGE" "$WORK/stage.old.$$" 2>/dev/null || rm -rf "$STAGE"
fi
mkdir -p "$STAGE/ko" "$STAGE/bin"
cp "$OUT/f2fs_io-aarch64" "$STAGE/bin/f2fs_io"
chmod 755 "$STAGE/bin/f2fs_io"
# 所有模块脚本统一从 module/*.sh 收，新增脚本不用改这里（check-keys.sh 兜底校验）
for f in "$ROOT"/module/*.sh; do
    cp "$f" "$STAGE/"
done
cp "$ROOT/module/config.conf.example" "$STAGE/"
cp "$ROOT/module/module.prop" "$STAGE/"   # 模块清单，zip 缺它 ksud 拒装
cp "$ROOT/module/icon.png" "$STAGE/"      # KernelSU 管理器列表图标
chmod 755 "$STAGE"/*.sh
chmod 644 "$STAGE/config.conf.example"
cp -r "$ROOT/module/webroot" "$STAGE/webroot"

# WebUI 单文件化：管理器的 WebView 对外部 js/css 的相对加载行为不一，
# 打包时把 common.js / style.css 内联进各页面，产物不依赖相对资源。
python3 - "$STAGE/webroot" <<'PYEOF'
import sys, pathlib
w = pathlib.Path(sys.argv[1])
css = (w / 'style.css').read_text()
js = (w / 'common.js').read_text()
for page in w.glob('*.html'):
    s = page.read_text()
    s = s.replace('<link rel="stylesheet" href="style.css">',
                  '<style>\n' + css + '\n</style>')
    s = s.replace('<script src="common.js"></script>',
                  '<script>\n' + js + '\n</script>')
    page.write_text(s)
PYEOF
# 产物不再引用外部文件；源文件保留供开发，但设备上多余，删掉避免混淆
rm -f "$STAGE/webroot/common.js" "$STAGE/webroot/style.css"
cp -r "$ROOT/module/apk" "$STAGE/apk"

missing=0
for m in "${MODULES[@]}"; do
    if [ -f "$OUT/$m-$KMI.ko" ]; then
        cp "$OUT/$m-$KMI.ko" "$STAGE/ko/$m.ko"
    else
        echo "MISSING: $m-$KMI.ko" >&2
        missing=1
    fi
done
if [ "$missing" -ne 0 ]; then
    echo "abort: missing module artifacts" >&2
    exit 1
fi

VER="$(sed -n 's/^version=//p' "$ROOT/module/module.prop")"
# 文件名只保留模块名和版本：KMI 是构建参数，不是用户要区分的东西
ZIP="$OUT/zram-xq-dq72-${VER}.zip"
# zip 是增量更新：同名 zip 里已删掉的旧文件会残留。必须先删。
[ -f "$ZIP" ] && rm -f "$ZIP"
( cd "$STAGE" && zip -qr1 "$ZIP" . )

echo
echo "upstream : $SHA"
echo "output   : $ZIP"
sha256sum "$ZIP" "$STAGE"/ko/*.ko
