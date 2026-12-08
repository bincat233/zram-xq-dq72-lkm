#!/system/bin/sh
MODDIR=${0%/*}
insmod "$MODDIR/ko/lz4k.ko"
insmod "$MODDIR/ko/lz4kd.ko"
insmod "$MODDIR/ko/lz4k_oplus.ko"
