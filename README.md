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

- **`post-fs-data.sh`**：`insmod` 三个算法模块（把算法注册进 crypto），按 `config.conf`
  写 `comp_algorithm`，把 `zram_size` 投递给 `persist.sys.extramdisksize`，再应用内核 VM 参数
- **`service.sh`**：`zram_disabled=1` 时拆掉系统刚建好的 zram；否则在 swap 未启用时兜底纠正算法
- **`apply_zram.sh`**：配置与 zram 的**唯一写入入口**，见下
- **`uninstall.sh`**：`rmmod` 三个模块

切算法或改大小都必须先 `reset`：zram 已初始化（`disksize != 0`）时写 `comp_algorithm`
会返回 `-EBUSY`，写 `disksize` 也只对未初始化的设备有效。这是内核的限制，不是权限问题。

## 配置

所有配置集中在模块目录下的 `config.conf`（`key=value`，`#` 开头是注释）：

| 键 | 说明 |
|---|---|
| `comp_algorithm` | 压缩算法，默认 `lz4kd` |
| `zram_size` | 容量，GB。`0` = 系统默认（RAM 的一半）；`2`-`24` 为具体值 |
| `zram_size_choices` | WebUI 显示的档位，逗号分隔，**只有列出的值可选**。装之前按本机内存手填 |
| `zram_disabled` | `1` = 关闭虚拟内存 |
| `swappiness` 等 8 项 | 内核 VM 参数，见文件内注释 |

`zram_size` 和 `zram_disabled` **互相独立**：关闭时 `zram_size` 仍然保留，
重新打开会恢复这个容量，不用重新指定。

`config.conf` 本身**不打进 zip**，zip 里只有 `config.conf.example` 模板，
`customize.sh` 在安装时用它生成 `config.conf`。

> ksud 会先清空模块目录再解压，所以**重装会以模板为准**。模块尚未发布，
> 暂时不做配置保留；改过的值请在重装前自行备份 `config.conf`。

### 档位为什么要手填

zram 的 `disksize` 是虚拟块设备容量，**内核写多大都接受**（实测 32GB 也能写进去）。
但它压缩后要占真实内存，lz4kd 实测约 2.7x，所以容量超过物理内存时，
压缩后仍可能把 RAM 撑满触发 OOM。

系统 `init.qcom.post_boot.sh` 自己的上限是 24GB，但那是给大内存机器准备的。
所以档位按本机内存手填，只在 `zram_size_choices` 里出现的大小可选：

```sh
zram_size_choices=0,2,4,6,8,10      # 11GB 机型（XQ-DQ72）
```

`0` 表示系统默认，即 RAM 的一半（本机 5.632GB），UI 上直接显示算出来的值。

### `apply_zram.sh`

```sh
apply_zram.sh -a lz4k -l            # 只切算法，沿用当前容量，立即生效
apply_zram.sh -s 8 -l               # 只改容量，立即生效
apply_zram.sh -a lz4kd -s 8 -l      # 两样一起改，只 reset 一次
apply_zram.sh -s -1 -l              # 关闭虚拟内存
apply_zram.sh -e -l                 # 重新打开，恢复之前记下的容量
apply_zram.sh -s 8                  # 只写配置，重启后生效
apply_zram.sh -t swappiness=80      # 写任意配置项
apply_zram.sh --show                # 打印配置与实际状态
apply_zram.sh --help
```

`-1` 只存在于命令行：解析后立刻转成 `zram_disabled=1`，**不会写进 `config.conf`**，
也**不会写进 `persist.sys.extramdisksize`**（系统把 `<=0` 一律当"默认"，写进去会污染语义，
也会和随模块附带的 Sony Virtual RAM 应用打架）。

### 注意：Android sh 的整数是 32 位

`4096 * 1048576` 会溢出成 `0`，`6442450944` 变成 `-2147483648`。
所有 MB/GB 到字节的换算都走 `awk`（双精度），容量比较用字符串判断。
修改这一块时别图省事写回 `$(( ))`。

## CLI / AI 接口一览

WebUI 的每个功能都有等价 CLI（模块目录 = `/data/adb/modules/zram_xq_dq72`，下称 `$D`），
供 shell、adb 或 AI 工作流直接调用。输出约定：成功 `SAVED:` / `OK...`，失败 `ERR:原因`。

```sh
D=/data/adb/modules/zram_xq_dq72

# zram：算法 / 容量 / 开关（-l 立即生效，会清空 zram swap；不带 -l 只写配置）
sh $D/apply_zram.sh -a lz4kd -s 6 -l        # 一起改，只 reset 一次
sh $D/apply_zram.sh -d -l                   # 关闭虚拟内存；-e -l 恢复
sh $D/apply_zram.sh --show                  # 配置 + 实际状态

# 内核 VM 参数：-t 写配置，apply_tune.sh 立即生效（二者可独立使用）
sh $D/apply_zram.sh -t swappiness=125 -t lru_gen=1
sh $D/apply_tune.sh

# swapfile：0=删文件，N=GB；--live 立即生效（改大小重建，丢 swap 数据）
sh $D/apply_swapfile.sh --size 6 --on --prio 32700 --live
sh $D/apply_swapfile.sh --size 0 --live     # swapoff 并删除
sh $D/apply_swapfile.sh --status

# lmkd：模式与阈值（阈值实时生效；模式切换会重启 lmkd）
sh $D/apply_lmkd.sh set lmkd_use_psi=1 lmkd_psi_partial_stall_ms=100
sh $D/apply_lmkd.sh status                  # 配置 + 实际属性值

# 内存时序采集（key=value 日志，schema 见 monitor.log 首行注释）
sh $D/apply_zram.sh -t monitor_capture=1 monitor_interval_sec=10
sh $D/monitor_daemon.sh start|stop|status   # start 前需 capture=1
```

状态查询统一用 `--status`（zram 的 `--show` 是同义旧名，保留兼容）。

GUI 与 CLI 混用：两边写同一个 `config.conf`（原子写入，最后完成者生效）。
CLI 改完配置后，WebUI 点刷新或重开页面即可看到新值；GUI 里未提交的编辑不会被轮询覆盖。

配置真值统一在 `$D/config.conf`；`config.conf.example` 是模板与字段说明，
`scripts/check-keys.sh` 校验两者与处理脚本一致。

## Swapfile

在 zram 之外可选挂一个文件 swap：`/data/swap.img`，由 `apply_swapfile.sh` 管理，
与 zram 互相独立（关虚拟内存不影响 swapfile，反之亦然）。

配置键（`config.conf`，全部留空 = 不干预）：

| 键 | 说明 |
|---|---|
| `swapfile_size` | 文件大小 GB。`0` = 删除文件；`N` = 确保存在且 N GB（改大小重建，丢 swap 数据） |
| `swapfile_enable` | `1` = 确保 swapon（文件缺失先建）；`0` = 确保 swapoff（文件保留） |
| `swapfile_prio` | swapon 优先级，默认 `32700`，须低于 zram 的 `32758` |

创建走内核推荐的 f2fs swapfile 姿势：`create → ioctl(F2FS_IOC_SET_PIN_FILE) → fallocate`，
大小向上取整到 2MB section。pin 过的文件不被 GC 搬移，swapon 直接通过对齐检查。
这需要模块自带的静态 `bin/f2fs_io`（上游 f2fs-tools 固定 commit 编译，
构建时自动完成，需要 NDK——GitHub runner 和本机 Android SDK 都有）。
`f2fs_io` 缺失时退回纯 fallocate，靠内核 aligned-write 迁移兜底（首次 swapon 慢，文件可能被 GC 搬走）。

```sh
apply_swapfile.sh --size 4 --on --prio 32700 --live   # 建 4GB 并挂载，立即生效
apply_swapfile.sh --size 0 --live                     # swapoff 并删除文件
apply_swapfile.sh --off                               # 只卸载，文件保留
apply_swapfile.sh --status                            # 查看配置与实际状态
```

开机时 `service.sh` / 热安装后 `hot_apply.sh` 调用 `apply_swapfile.sh auto`
按配置对齐实际状态；WebUI 主页有 Swapfile 卡片（档位/开关/优先级）。

## 构建

需要 docker 或 podman。

```sh
./build.sh                    # android13-5.15
./build.sh android14-6.1      # 其他 KMI
```

产物在 `dist/zram-xq-dq72-<version>-<kmi>.zip`。

开发辅助（本机 + adb 连着设备时）：

```sh
scripts/dev-push.sh     # module/ 整体推到设备模块目录并修权限，改完脚本一步生效
scripts/check-keys.sh   # 校验 config.conf.example 与各脚本认的键一致，build.sh 会自动跑
```

模块脚本共享 `module/lib.sh`（conf 读写 / 日志 / swap 工具探测 / set_prop）；
WebUI 三页共享 `webroot/common.js`（exec / toast / parseConf）。改公共文件要全页面回归。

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
| Virtual RAM 大小 | `config.conf` 的 `zram_size` / `zram_disabled`（属性 `persist.sys.extramdisksize` 在关闭时保持不动，单看它分不清"关闭"和"设为默认"） |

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

本项目用 `hot_apply.sh` 在安装后立刻重新 `insmod` 三个算法模块，并在
`zram_disabled=1` 时拆掉 zram。**算法切换本身仍需谨慎**：安装时系统 zram 通常已初始化
并启用了 swap，直接写 `comp_algorithm` 会返回 `-EBUSY`，所以 `hot_apply.sh` 只在
swap 未启用时才切，否则等下次开机由 `post-fs-data.sh` 处理。

### 模块里的 `.sh` 是 644，没有执行位

`ksud` 解压不保留可执行位。这不是问题——**KernelSU 用 `sh` 执行模块脚本**，
社区里带 WebUI 的模块（bindhosts、specter）也是同样做法，前端统一写
`sh /data/adb/modules/<id>/xxx.sh`。

所以模块内部调用脚本时：
- ✅ `sh "$MODDIR/apply_tune.sh"`
- ❌ `[ -x "$MODDIR/apply_tune.sh" ]`（永远为假）
- ❌ `"$MODDIR/apply_tune.sh"`（Permission denied）

注意 `post-fs-data.sh` 本身仍只在开机时执行——热安装只让模块**文件**和
`hot_apply.sh` 立即生效。

## 开机流程（为什么不自己碰 swap）

系统的 `/vendor/bin/init.qcom.post_boot.sh` 负责 `swapoff → reset → disksize →
mkswap → swapon -p 32758`。本模块**不重复这些动作**：

- `post-fs-data.sh` 早于系统脚本，那时 zram 还没初始化（`disksize=0`），
  直接写好 `comp_algorithm`、把 `zram_size` 投递给 `persist.sys.extramdisksize`，
  系统随后重建 zram 时会沿用
- `service.sh` 晚于系统脚本，只做两件事：`zram_disabled=1` 时拆掉系统建好的 zram；
  算法不符且 swap 未启用时纠正

### 预期环境与兼容范围

**一等支持**（完整功能、实机验证）：

- Sony Xperia 1 V（XQ-DQ72）原厂系统 Android 13-15（KMI `android13-5.15`，
  GKI 保证同 KMI 升级后 .ko 仍可加载）
- [Sun_Dream 的 Android 17 移植包](https://www.coolapk.com/)（Xperia 1 VIII 移植），
  兼容细节见上一节

**二等支持**（核心功能可用，算法模块可能降级，未实机验证）：

- Sony Xperia 5 V（XQ-DC72）：同代骁龙 8 Gen 2、同 KMI `android13-5.15`，
  原厂系统预期与 1 V 等价（推断，欢迎反馈）
- 上述机型的 LineageOS 等第三方 ROM：zram 由 fs_mgr 按 `fstab.zram`
  （RAM 的 50%，自带 512MB writeback backing）建立，本模块的属性投递无效。
  service.sh 会**接管式重建**：检测到 fs_mgr zram（prio ≤ 0）后按本模块配置
  重建（swapoff → reset → 算法 → 容量 → swapon -p 32758）；未配置容量时
  保留 fstab 的 50%。算法能否换回 lz4k 系取决于 .ko 与 Lineage 内核的
  vermagic/CRC 兼容性，不行则回退到内核自带算法；swapfile、内核 VM 参数、
  lmkd 配置、时序采集不受影响

**不承诺**：其他机型、其他 KMI、非 QCOM 的索尼机型（MTK 开机脚本体系不同）。

判定标准很简单：`uname -r` 含 `android13-5.15` 则 .ko 可加载；存在
`init.qcom.post_boot.sh` 或 `init.ramextend.sh` 则容量管理可用；都缺则模块
自动降级为「swapfile + VM 调优 + lmkd + 采集」。

「关闭虚拟内存」是唯一需要在本模块内绕一圈的状态：`persist.sys.extramdisksize`

### 支持的 ROM：原生 Sony 与 Sun_Dream 的 Android 17 移植包

模块面向两种开机脚本环境，已做兼容：

- **原生 Sony 包（Android 13-15）**：`init.qcom.post_boot.sh` 建可靠，默认容量 RAM/2
- **[@Sun_Dream 的 Android 17 移植包](https://www.coolapk.com/)（Xperia 1 VIII 移植）**：
  换成 `init.ramextend.sh` 建可靠，默认容量 RAM 的 75%（上限 6144MB）。
  它优先读 `persist.vendor.ramextend.extramdisksize`，空了才回退
  `persist.sys.extramdisksize`——所以本模块**两个属性都投递**，
  避免 vendor 侧残留旧值导致容量改动失效
  （该 ROM 里此脚本取自 Xperia 1 VIII，本机内核没有对应的 ramextend 驱动节点，
  脚本中回写相关功能的步骤会失败，但 zram 建可靠的主链路不受影响；
  `use_dedup`/memcg 调参等功能缺失属预期）

早期版本在 `service.sh` 里自己 `swapon -p 32758`，结果 `service.sh` 环境里解析到的是
BusyBox 的 `swapon`，不认识 `-p`，重试 10 次全失败，导致开机后 swap 未启用。

## 致谢

本模块站在这些项目之上，感谢原作者们的无私工作：

- [misaka5202/zram-lkm](https://github.com/misaka5202/zram-lkm) ——
  lz4k / lz4kd / lz4k_oplus 算法模块的源头，本项目的构建方式也沿用其 CI 思路
- [f2fs-tools](https://git.kernel.org/pub/scm/linux/kernel/git/jaegeuk/f2fs-tools.git/)
  （Jaegeuk Kim 与 f2fs 社区）—— swapfile 创建依赖的 `f2fs_io` 来自这里
- [ylarod/ddk-min](https://github.com/ylarod/ddk-min) ——
  开箱即用的 GKI DDK 编译镜像
- [KernelSU](https://github.com/tiann/KernelSU) 及 Nova 分支 ——
  模块框架与 WebUI 运行环境
- [Scene 工具箱](https://omarea.com/)的 swap-controller 模块 —— swapfile 管理思路的参考实现

另有华为 / OPPO 在自家内核中的 zram 算法实现（lz4k 系列的最初来源）与
[f2fs swapfile 推荐姿势](https://android.googlesource.com/kernel/common-patches/+/f9499d470db1077bdae67dabe7d4476da44663be/android-mainline/FROMLIST-f2fs-avoid-swapon-failure-by-giving-a-warning-first.patch)
的内核补丁作者（Jaegeuk Kim、Chao Yu）。
