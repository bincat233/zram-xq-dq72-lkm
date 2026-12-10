#!/usr/bin/env bash
# 校验 config.conf.example 的键登记完整性：
#   1. 每个脚本认的键都在 example 里有注释登记
#   2. example 里的每个键都有脚本处理（conf_get / KNOWN_KEYS / KNOWN）
# 新增配置键时两边都要改，本脚本在 build.sh 里跑，漏一边直接构建失败。
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"

# example 里登记的键
example_keys=$(grep -v '^[[:space:]]*#' module/config.conf.example \
    | grep -oP '^[a-z_0-9]+(?==)' | sort -u)

# 脚本侧认的键：KNOWN_KEYS/KNOWN 列表 + 所有 conf_get 调用
script_keys=$(
    {
        sed -n '/^KNOWN_KEYS="/,/"/p' module/apply_zram.sh | tr -d '"\\' | grep -oP "[a-z][a-z_0-9]*"
        sed -n '/^KNOWN="/,/"/p' module/apply_lmkd.sh | tr -d '"\\' | grep -oP "[a-z][a-z_0-9]*"
        grep -rhoP "conf_get [\"']?\K[a-z_0-9]+" module/*.sh
    } | sort -u | grep -v '^\s*$'
)

fail=0
for k in $script_keys; do
    grep -q "^$k=" module/config.conf.example || { echo "MISSING in example: $k"; fail=1; }
done
for k in $example_keys; do
    grep -qx "$k" <<<"$script_keys" || { echo "ORPHAN (no handler): $k"; fail=1; }
done

[ "$fail" = 0 ] && echo "check-keys: OK ($(wc -l <<<"$example_keys") keys)" || exit 1
