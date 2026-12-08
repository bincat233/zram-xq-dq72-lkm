# zram-xq-dq72-lkm

为 **Sony Xperia 1 V (XQ-DQ72)** 定制的 zram 压缩算法 KernelSU 模块。

本身不实现任何压缩算法，只做三件事：**从上游拉取最新实现 → 用 DDK 镜像编译 → 打成本机能用的模块 zip**。

设备：Sony Xperia 1 V（XQ-DQ72），内核 KMI `android13-5.15`。

## 为什么需要这个项目

上游 [misaka5202/zram-lkm](https://github.com/misaka5202/zram-lkm) 提供了 7 个 zram 扩展算法模块，
但直接用它的 release 包在本机会出两个问题：

1. **`zram_list` / `842` / `lz4hc` 会让内核 panic**。它们通过 kprobe 解析
   `kallsyms_lookup_name`，而目标内核开了 `CONFIG_CFI_CLANG=y`，CFI 校验间接调用
   目标时直接触发内核崩溃：

   ```
   Kernel panic - not syncing: CFI failure (target: kallsyms_lookup_name+0x0/0x1a4)
   ```

2. **官方 release 里缺 `lz4k_oplus`**。上游构建脚本对单模块失败只记 warning，
   `lz4k_oplus` 因一个 `-Wdeclaration-after-statement` 告警编不过，产物就静默缺失了。

所以本项目只取需要的三个算法，并把 `lz4k_oplus` 的编译选项补上。

## 包含的算法

| 模块 | 算法 | 说明 |
|---|---|---|
| `lz4k` | LZ4K | 华为 LZ4 内核优化版 |
| `lz4kd` | LZ4K-delta | 华为 delta 变体，对相似页更省。**模块默认切换到它** |
| `lz4k_oplus` | LZ4K (OPPO) | OPPO 分支变体 |

不含：`zram_list`、`842`、`lz4hc`（见上，CFI 下会崩）、`zstdn`（依赖的 zstd 单遍 API
本内核没有）。

## 模块行为

- **`post-fs-data.sh`**：`insmod` 三个算法模块，把算法注册进 crypto
- **`service.sh`**：等系统建好 zram 后，把 `comp_algorithm` 切到 `lz4kd`，
  **zram 大小完全沿用系统默认**（本机实测 6GB）
- **`uninstall.sh`**：`rmmod` 三个模块

切算法必须先 `reset`：zram 已初始化（`disksize != 0`）时写 `comp_algorithm`
会返回 `-EBUSY`，这是内核的限制，不是权限问题。

## 构建

需要 docker 或 podman。

```sh
./build.sh                    # android13-5.15
./build.sh android14-6.1      # 其他 KMI
```

产物在 `dist/zram-xq-dq72-<version>-<kmi>.zip`。

### 为什么用 DDK 镜像

`ghcr.io/ylarod/ddk-min:<kmi>-<tag>` 里带着该 KMI 的 `vmlinux` + `Module.symvers` +
头文件 + clang 工具链，内核树位于 `/opt/ddk/kdir/<kmi>`。编译外挂模块只需要：

```sh
make -C /opt/ddk/kdir/android13-5.15 M=<模块源码目录> modules
```

完整编译一遍内核要 40 分钟（Full LTO 更久），DDK 镜像只要几十秒。上游 CI 用的也是这个镜像。

同一 KMI 的导出符号由 GKI ABI 冻结，模块可以跨厂商内核通用——本机上已实测官方
预编译的 `lz4k` / `lz4kd` 能直接加载进 Sony 内核。

### 手动构建（不用容器）

```sh
# 1. 准备一棵与目标内核同源码、同 config 的树
git clone --depth 1 -b android13-5.15.189_r00 https://android.googlesource.com/kernel/common
cd common
# 从设备 boot.img 提取真实 .config：
#   curl -s <aosp>/scripts/extract-ikconfig | bash -s boot.img > .config
# 改这几项避免构建失败：
#   CONFIG_UNUSED_KSYMS_WHITELIST=""      # 默认指向 AOSP 构建机路径
#   # CONFIG_MODULE_SIG is not set        # OpenSSL 3+ 缺 ENGINE_* 符号
#   # CONFIG_TRIM_UNUSED_KSYMS is not set # 否则 Module.symvers 只剩几行
make ARCH=arm64 LLVM=1 olddefconfig
make ARCH=arm64 LLVM=1 modules_prepare
make ARCH=arm64 LLVM=1 -j$(nproc) vmlinux modules   # 约 40 分钟

# 2. 编译算法模块
git clone https://github.com/misaka5202/zram-lkm
cd zram-lkm && git apply ../patch/lz4k_oplus-build-flag.patch
make -C <内核树> M=$PWD/extra/lz4kd ARCH=arm64 LLVM=1 modules
```

## 跟进上游

`build.sh` 默认拉 `main` 分支最新提交，构建时会打印 commit SHA。
上游更新后直接重跑即可，本项目不改上游任何算法代码（`lz4k_oplus` 的补丁只放宽编译告警）。

**上游更新后请重新验证**：模块清单是否需要调整、新版本是否引入了用 kprobe 的模块。

## 许可

| 组件 | 来源 | 许可 |
|---|---|---|
| `lz4k` / `lz4kd` | 华为（经 zram-lkm） | GPL-2.0 |
| `lz4k_oplus` | OPPO 分支（经 zram-lkm） | GPL-2.0 |
| 模块脚本、构建脚本 | 本项目 | GPL-2.0 |

算法实现全部来自上游仓库，本项目不包含其源码。

## WebUI 显示的内容

| 项 | 来源 |
|---|---|
| 当前算法 | `/sys/block/zram0/comp_algorithm` 中方括号标出的项 |
| 总 RAM | `/proc/meminfo` 的 `MemTotal` |
| ZRAM 占用 | `/sys/block/zram0/mm_stat` 第 3 字段 `mem_used_total`（压缩数据 + 元数据 + 分配器开销，即 zram 真正吃掉的物理内存） |
| ZRAM 大小 | `/sys/block/zram0/disksize`（虚拟块设备容量，swap 看到的值） |
| Virtual RAM 大小 | `getprop persist.sys.extramdisksize` |

「ZRAM 占用」与「ZRAM 大小」不是一回事：前者是实际内存消耗，后者是虚拟容量，
两者之差由压缩比决定。

## 已知问题

### WebUI 手动推送后报 "non-injected object"

用 `adb push` 直接覆盖 `/data/adb/modules/<id>/webroot/` 下的文件会把 SELinux context
设成 `adb_data_file`，KernelSU 注入的 `window.ksu` 对象随之失效，页面所有 API 调用报：

```
Error invoking exec: Java bridge method can't be invoked on a non-injected object
```

**正确做法**：一律用 `ksud module install <zip>` 重装模块，不要手动推 webroot 文件。
如果已经推过了，用下面的命令把 context 改回来：

```sh
su -c 'M=/data/adb/modules/zram_xq_dq72; \
  find "$M" -type f -exec chcon u:object_r:system_file:s0 {} \; ; \
  find "$M" -type d -exec chcon u:object_r:system_file:s0 {} \;'
```

### WebUI 的 JS 接口

Nova/KernelSU 通过 `addJavascriptInterface(..., "ksu")` 注入的是**回调式**接口：

```js
ksu.exec(cmd, JSON.stringify(options), callbackName)
// 稍后 window[callbackName](errno, stdout, stderr) 被调用
```

`kernelsu` npm 包的 `exec()` 只是对它的 Promise 封装。WebView 里没有打包器，
裸 `import { exec } from 'kernelsu'` 无法解析，本项目直接在页面里实现等价封装。

## 免重启更新（Hot Install）

SukiSU-Nova 支持模块热安装（`userspace/ksud/src/hot_install.rs`）：
安装脚本里请求后，ksud 会把 staged 目录直接覆盖到 `/data/adb/modules/`，
并立即执行指定脚本，省掉重启。

在 `customize.sh` 里请求：

```sh
MODULE_HOT_INSTALL_REQUEST=true
MODULE_HOT_RUN_SCRIPT=hot_apply.sh
```

本项目用 `hot_apply.sh` 在安装后立刻重新 `insmod` 三个算法模块。
**算法切换本身仍需谨慎**：安装时系统 zram 通常已初始化并启用了 swap，
直接写 `comp_algorithm` 会返回 `-EBUSY`，所以 `hot_apply.sh` 只在 swap 未启用时才切，
否则等下次开机由 `post-fs-data.sh` 处理。

注意 `post-fs-data.sh` 本身仍只在开机时执行——热安装只让模块**文件**和
`hot_apply.sh` 立即生效。

## 开机流程（为什么不自己碰 swap）

系统的 `/vendor/bin/init.qcom.post_boot.sh` 负责 `swapoff → reset → disksize →
mkswap → swapon -p 32758`。本模块**不重复这些动作**：

- `post-fs-data.sh` 在 zram 尚未初始化时写好 `comp_algorithm`，系统重建 zram 时沿用
- `service.sh` 只做兜底检查

早期版本在 `service.sh` 里自己 `swapon -p 32758`，结果 `service.sh` 环境里解析到的是
BusyBox 的 `swapon`，不认识 `-p`，重试 10 次全失败，导致开机后 swap 未启用。
