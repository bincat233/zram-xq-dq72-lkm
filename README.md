# zram-xq-dq72-lkm

为 **Sony Xperia 1 V (XQ-DQ72)** 定制的 zram 压缩算法 KernelSU 模块。

本身不实现任何压缩算法，只做三件事：**从上游拉取最新实现 → 用 DDK 镜像编译 → 打成本机能用的模块 zip**。

目标内核：`5.15.189-android13-8-00004-g1c3825f8ac0a-ab14110541`（KMI `android13-5.15`）。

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
