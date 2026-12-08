# 说明这个补丁存在的原因

`zram-lkm` 上游的 `extra/lz4k_oplus/lz4k_decompress.c` 在语句之后声明变量
（`const BYTE *volatile source_end = ...` 出现在 `if` 语句之后），

内核用 `-Werror` 编译，clang 报：

```
error: mixing declarations and code is a C99 extension [-Werror,-Wdeclaration-after-statement]
```

上游 CI 没有为 `lz4k_oplus` 加这个编译选项，所以 v0.1.7 的 release 里没有它
（`build_modules.sh` 单模块失败只记 warning，产物直接缺失）。

修法：在 `extra/lz4k_oplus/Makefile` 的 `ccflags-y` 追加
`-Wno-declaration-after-statement`。

改动本身不修改算法代码，只是放宽编译告警。
