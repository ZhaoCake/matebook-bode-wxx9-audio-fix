#!/usr/bin/env bash
# 回滚 MateBook BoDE-WXX9 音频修复。
# 默认保留已下载的固件副本（项目内 firmware/ 目录不动），只撤销系统配置。
set -euo pipefail

FW_DEST="/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin"
MODPROBE_FILE="/etc/modprobe.d/sound.conf"

KEEP_FIRMWARE=0
PURGE_STATE=0
NO_INITRAMFS=0

usage() {
    cat <<EOF
用法: sudo bash $(basename "$0") [选项]

选项:
  --keep-firmware    保留 ${FW_DEST}（默认删除）
  --purge-state      同时备份并移除 /var/lib/alsa/asound.state
  --no-initramfs     跳过重建 initramfs（不推荐）
  -h, --help         显示本帮助

注意: 回滚后需要重启系统。
EOF
}

die()  { echo "错误: $*" >&2; exit 1; }
info() { echo "==> $*"; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keep-firmware) KEEP_FIRMWARE=1; shift ;;
        --purge-state)   PURGE_STATE=1; shift ;;
        --no-initramfs)  NO_INITRAMFS=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               die "未知参数: $1（使用 --help 查看帮助）" ;;
    esac
done

if [[ ${EUID} -ne 0 ]]; then
    die "请使用 root 权限运行：sudo bash $0"
fi

TS="$(date +%Y%m%d-%H%M%S)"

if [[ -f "$MODPROBE_FILE" ]]; then
    mv -f "$MODPROBE_FILE" "${MODPROBE_FILE}.bak.${TS}"
    info "已移走 ${MODPROBE_FILE} -> ${MODPROBE_FILE}.bak.${TS}"
else
    info "${MODPROBE_FILE} 不存在，跳过"
fi

if [[ $KEEP_FIRMWARE -eq 0 ]]; then
    if [[ -f "$FW_DEST" ]]; then
        rm -f "$FW_DEST"
        info "已删除固件: ${FW_DEST}"
    else
        info "固件 ${FW_DEST} 不存在，跳过"
    fi
fi

if [[ $PURGE_STATE -eq 1 && -f /var/lib/alsa/asound.state ]]; then
    mv -f /var/lib/alsa/asound.state "/var/lib/alsa/asound.state.bak.${TS}"
    info "已备份并移走 /var/lib/alsa/asound.state"
fi

if [[ $NO_INITRAMFS -eq 0 ]]; then
    if command -v dracut >/dev/null 2>&1; then
        info "重建 initramfs（dracut，所有已安装内核）..."
        dracut -f --regenerate-all -p
    elif command -v mkinitcpio >/dev/null 2>&1; then
        info "重建 initramfs（mkinitcpio）..."
        mkinitcpio -P
    elif command -v update-initramfs >/dev/null 2>&1; then
        info "重建 initramfs（update-initramfs）..."
        update-initramfs -u -k all
    else
        echo "警告: 未找到 initramfs 重建工具，请手动重建后重启。" >&2
    fi
fi

cat <<'EOF'

==> 回滚完成，请重启：
    sudo reboot

回滚后系统将回到修复前状态（SOF 仍会错误匹配 ES8336，声卡可能再次不可用）。
EOF
