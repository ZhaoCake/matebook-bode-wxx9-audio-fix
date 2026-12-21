#!/usr/bin/env bash
# 修复华为 MateBook BoDE-WXX9（Tiger Lake + Conexant SN6140 + 幽灵 ACPI ESSX8336）
# 在 Linux 下“无声卡”的问题。
#
# 做法：安装 Tiger Lake AVS 基础固件，并通过 /etc/modprobe.d/sound.conf
# 设置 snd-intel-dspcfg dsp_driver=4，绕过错误匹配 ES8336 的 SOF 驱动，
# 同时启用 HDA 模拟输出与 DSP 数字麦克风（DMIC）。
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
FW_DEST="/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin"
MODPROBE_FILE="/etc/modprobe.d/sound.conf"
MARKER="# Managed by matebook-bode-wxx9-audio-fix"

FW_MIN_VERSION="10.29.0.5646"
FIRMWARE_ARG=""
NO_INITRAMFS=0
IGNORE_CONFLICTS=0
TMP_DIR=""

usage() {
    cat <<EOF
用法: sudo bash $(basename "$0") [选项]

选项:
  --firmware PATH     使用指定的固件文件（例如自行从华为驱动包提取的 dsp_fw_release.bin）
  --no-initramfs      跳过重建 initramfs（不推荐）
  --ignore-conflicts  发现其他 dsp_driver 配置时仍然继续（不推荐）
  -h, --help          显示本帮助

默认流程:
  1. 查找固件：--firmware → firmware/dsp_basefw.bin → 已安装的固件 → 自动下载
     （自动下载调用 scripts/fetch-firmware.sh，约 102 MB）
  2. 安装到 ${FW_DEST}
  3. 写入 ${MODPROBE_FILE}: options snd-intel-dspcfg dsp_driver=4
  4. 重建 initramfs（dracut / mkinitcpio / update-initramfs）
  5. 如果当前已经存在 DMIC 声卡，则把 DMIC 增益设为 100% 并保存

完成后重启，再运行 scripts/verify-audio.sh 检查。
EOF
}

die()  { echo "错误: $*" >&2; exit 1; }
warn() { echo "警告: $*" >&2; }
info() { echo "==> $*"; }

cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

while [[ $# -gt 0 ]]; do
    case "$1" in
        --firmware)
            [[ $# -ge 2 ]] || die "--firmware 需要一个文件路径"
            FIRMWARE_ARG="$2"; shift 2 ;;
        --no-initramfs)
            NO_INITRAMFS=1; shift ;;
        --ignore-conflicts)
            IGNORE_CONFLICTS=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            die "未知参数: $1（使用 --help 查看帮助）" ;;
    esac
done

if [[ ${EUID} -ne 0 ]]; then
    die "请使用 root 权限运行：sudo bash $0"
fi

validate_firmware() {
    local f="$1"
    [[ -f "$f" ]] || { echo "固件文件不存在: $f" >&2; return 1; }

    local magic
    magic="$(head -c 4 "$f" 2>/dev/null || true)"
    [[ "$magic" == '$AE1' ]] || { echo "不是有效的 AVS 固件（缺少 \$AE1 头部）: $f" >&2; return 1; }

    local size
    size="$(stat -c %s "$f" 2>/dev/null || echo 0)"
    (( size > 500000 )) || { echo "固件文件大小异常（${size} 字节）: $f" >&2; return 1; }

    if command -v python3 >/dev/null 2>&1; then
        python3 - "$f" "$FW_MIN_VERSION" <<'PY'
import struct
import sys

path, min_version = sys.argv[1], tuple(int(x) for x in sys.argv[2].split("."))
data = open(path, "rb").read()
offset = data.find(b"$AM1")
if offset < 0:
    print("找不到 ADSPFW 清单（$AM1）", file=sys.stderr)
    sys.exit(1)
version = struct.unpack_from("<HHHH", data, offset + 28)
print(".".join(map(str, version)))
if version < min_version:
    print(
        "固件版本 %s 低于内核要求的最低版本 %s" % (".".join(map(str, version)), sys.argv[2]),
        file=sys.stderr,
    )
    sys.exit(1)
PY
    else
        echo "unknown"
    fi
}

# ---------- 1. 检查冲突的 dsp_driver 配置 ----------
check_conflicts() {
    local found=0 f
    local files=()
    shopt -s nullglob
    files=(/etc/modprobe.d/*.conf /etc/default/grub /etc/kernel/cmdline)
    shopt -u nullglob

    for f in "${files[@]}"; do
        [[ "$f" == "$MODPROBE_FILE" ]] && continue
        [[ -f "$f" ]] || continue
        if grep -nE 'dsp_driver[= ]' "$f" >/dev/null 2>&1; then
            echo "  ${f}:" >&2
            grep -nE 'dsp_driver[= ]' "$f" >&2 || true
            found=1
        fi
    done

    if grep -qE '(^|[[:space:]])snd[-_]intel[-_]dspcfg\.dsp_driver=' /proc/cmdline 2>/dev/null; then
        echo "  内核命令行 (/proc/cmdline):" >&2
        tr ' ' '\n' </proc/cmdline | grep -E 'snd[-_]intel[-_]dspcfg\.dsp_driver=' >&2 || true
        found=1
    fi

    if [[ $found -eq 1 ]]; then
        if [[ $IGNORE_CONFLICTS -eq 1 ]]; then
            warn "发现其他 dsp_driver 配置，但已指定 --ignore-conflicts，继续执行。"
        else
            die "发现其他 dsp_driver 配置，可能与 dsp_driver=4 冲突。请先删除/修改上述配置，或加 --ignore-conflicts 强制继续。"
        fi
    fi
}

# ---------- 2. 获取并校验固件 ----------
locate_firmware() {
    local candidate

    if [[ -n "$FIRMWARE_ARG" ]]; then
        [[ -f "$FIRMWARE_ARG" ]] || die "找不到 --firmware 指定的文件: $FIRMWARE_ARG"
        candidate="$FIRMWARE_ARG"
    elif [[ -f "${PROJECT_DIR}/firmware/dsp_basefw.bin" ]]; then
        candidate="${PROJECT_DIR}/firmware/dsp_basefw.bin"
    elif [[ -f "$FW_DEST" ]]; then
        candidate="$FW_DEST"
    else
        TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/matebook-install.XXXXXX")"
        info "本地没有固件，调用 fetch-firmware.sh 下载并提取..."
        bash "${PROJECT_DIR}/scripts/fetch-firmware.sh" --out "${TMP_DIR}/dsp_basefw.bin" \
            || die "获取固件失败。可手动下载驱动包后使用 --firmware 指定固件文件。"
        candidate="${TMP_DIR}/dsp_basefw.bin"
    fi

    local ver
    ver="$(validate_firmware "$candidate")" || die "固件校验失败: $candidate"
    FW_VERSION="$ver"
    FW_SRC="$(readlink -f "$candidate")"
}

# ---------- 3. 安装固件与 modprobe 配置 ----------
install_files() {
    local cwd_ver="${FW_VERSION:-unknown}"
    info "使用固件（版本 ${cwd_ver}）: ${FW_SRC}"

    mkdir -p "$(dirname "$FW_DEST")"
    if [[ "$FW_SRC" != "$(readlink -f "$FW_DEST" 2>/dev/null || true)" ]]; then
        if [[ -f "$FW_DEST" ]] && ! cmp -s "$FW_SRC" "$FW_DEST"; then
            local bak="${FW_DEST}.bak.$(date +%Y%m%d-%H%M%S)"
            cp -a "$FW_DEST" "$bak"
            warn "已备份原固件到 ${bak}"
        fi
        install -m 0644 "$FW_SRC" "$FW_DEST"
        info "已安装固件: ${FW_DEST}"
    else
        chmod 0644 "$FW_DEST"
        info "固件已位于目标路径: ${FW_DEST}"
    fi

    mkdir -p /etc/modprobe.d
    if [[ -f "$MODPROBE_FILE" ]] && ! grep -qF "$MARKER" "$MODPROBE_FILE" 2>/dev/null; then
        local bak="${MODPROBE_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
        cp -a "$MODPROBE_FILE" "$bak"
        info "已备份原配置到 ${bak}"
    fi

    cat > "$MODPROBE_FILE" <<EOF
${MARKER}
# Huawei MateBook BoDE-WXX9 (8086:a0c8, Conexant SN6140 + ghost ACPI ES8336)
# SOF wrongly matches non-existent ACPI ES8336; use AVS for HDA + DSP DMIC.
options snd-intel-dspcfg dsp_driver=4
EOF
    info "已写入 ${MODPROBE_FILE}（dsp_driver=4）"
}

# ---------- 4. 重建 initramfs ----------
rebuild_initramfs() {
    if [[ $NO_INITRAMFS -eq 1 ]]; then
        warn "已跳过 initramfs 重建（--no-initramfs）。建议重启前手动重建。"
        return
    fi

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
        warn "未找到 dracut / mkinitcpio / update-initramfs，跳过 initramfs 重建。"
    fi
}

# ---------- 5. 如 DMIC 已存在，设置并保存增益 ----------
configure_dmic_if_present() {
    if command -v amixer >/dev/null 2>&1 && amixer -c DMIC sget DMIC >/dev/null 2>&1; then
        info "检测到 DMIC 声卡，设置增益为 100% 并保存..."
        amixer -c DMIC sset DMIC 100% >/dev/null
        if command -v alsactl >/dev/null 2>&1; then
            alsactl store >/dev/null 2>&1 || warn "alsactl store 失败，重启后请手动保存。"
        fi
    else
        info "当前未检测到 DMIC 声卡（重启前正常）。重启后请执行："
        echo "    sudo amixer -c DMIC set DMIC 100%"
        echo "    sudo alsactl store"
    fi
}

info "开始安装 MateBook BoDE-WXX9 音频修复"
check_conflicts
locate_firmware
install_files
rebuild_initramfs
configure_dmic_if_present

cat <<'EOF'

==> 安装完成。请重启电脑：
    sudo reboot

重启后验证：
    bash scripts/verify-audio.sh
    # 可选：加 --test 做实际播放与录音测试
    bash scripts/verify-audio.sh --test

如果录音无声，执行一次：
    sudo amixer -c DMIC set DMIC 100%
    sudo alsactl store

在桌面/WirePlumber 设置中：
    输出选择 AVS HD-Audio
    输入选择 AVS DMIC
EOF
