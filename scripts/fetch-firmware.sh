#!/usr/bin/env bash
# 从微软更新目录（Microsoft Update Catalog）的 Intel 音频驱动包中提取
# Tiger Lake AVS 基础固件，并校验版本与哈希。
#
# 默认输出: <项目根目录>/firmware/dsp_basefw.bin
# 依赖: curl、7z（p7zip/7zip）、sha256sum、python3（可选，用于固件版本校验）
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
DEFAULT_OUT="${PROJECT_DIR}/firmware/dsp_basefw.bin"

# Microsoft Update Catalog: Intel(R) Corporation System Driver Update (10.29.0.12635)
# 搜索关键字: INTELAUDIO\DSP_CTLR_DEV_A0C8
CAB_URL="https://catalog.s.download.windowsupdate.com/c/msdownload/update/driver/drvs/2026/04/ee7662ca-be0e-4fcc-9a05-d2e0b4303ef3_5a5b3060ea962b9e1472a7add34aee0b3ae0e017.cab"
CAB_SHA256="5a72a9b297e7ed8c81bd23ed5a5e33643a7d91331779874ced2b166a49982153"

# 固件 Fw/dsp_fw_tgl_release.bin 的 SHA-256 与内核要求的最低版本
FW_SHA256="b7f8dcf95f740aac0a8573016d62d8d5abee1944cb87553d6959a74d762c176c"
FW_MIN_VERSION="10.29.0.5646"

OUT="$DEFAULT_OUT"
CAB_FILE=""
FORCE=0
TMP_DIR=""

usage() {
    cat <<EOF
用法: $(basename "$0") [选项]

选项:
  --out PATH     保存固件的路径（默认: ${DEFAULT_OUT}）
  --cab FILE     使用本地已下载的 Intel 驱动 CAB（跳过联网下载）
  --force        即使目标文件已存在且有效，也重新提取/覆盖
  -h, --help     显示本帮助

说明:
  - 默认从微软更新目录下载约 102 MB 的 Intel 音频驱动 CAB，
    校验 CAB 的 SHA-256 后用 7z 提取 Fw/dsp_fw_tgl_release.bin。
  - 提取出的固件版本为 10.29.0.12344，高于内核 AVS 驱动要求的 ${FW_MIN_VERSION}。
  - 如使用华为官方 Windows 驱动包，可自行解包后把 dsp_fw_release.bin
    传给 scripts/install.sh --firmware PATH。
EOF
}

die() { echo "错误: $*" >&2; exit 1; }
info() { echo "==> $*"; }

cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "缺少命令: $1${2:+（$2）}"
}

# 校验固件魔数、大小与版本；成功时在标准输出打印版本号。
validate_firmware() {
    local f="$1"
    [[ -f "$f" ]] || { echo "固件文件不存在: $f" >&2; return 1; }

    local magic
    magic="$(head -c 4 "$f" 2>/dev/null || true)"
    [[ "$magic" == '$AE1' ]] || { echo "不是有效的 cAVS/AVS 固件（缺少 \$AE1 头部）: $f" >&2; return 1; }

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
        echo "警告: 未找到 python3，跳过固件版本校验（仅做头部与大小检查）" >&2
        echo "unknown"
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out)
            [[ $# -ge 2 ]] || die "--out 需要一个路径"
            OUT="$2"; shift 2 ;;
        --cab)
            [[ $# -ge 2 ]] || die "--cab 需要一个文件路径"
            CAB_FILE="$2"; shift 2 ;;
        --force)
            FORCE=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            die "未知参数: $1（使用 --help 查看帮助）" ;;
    esac
done

if [[ -f "$OUT" && $FORCE -eq 0 ]]; then
    if ver="$(validate_firmware "$OUT" 2>/dev/null)"; then
        info "目标固件已存在且有效（版本 ${ver}）: $OUT"
        info "如需重新下载，请加 --force"
        exit 0
    fi
fi

need_cmd curl "用于下载驱动包"
need_cmd 7z "Fedora: sudo dnf install 7zip；Debian/Ubuntu: sudo apt install p7zip-full；Arch: sudo pacman -S 7zip"
need_cmd sha256sum
need_cmd awk

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/matebook-fw.XXXXXX")"
CAB_DOWNLOADED="${TMP_DIR}/package.cab"
EXTRACT_DIR="${TMP_DIR}/extract"

if [[ -n "$CAB_FILE" ]]; then
    [[ -f "$CAB_FILE" ]] || die "找不到本地 CAB 文件: $CAB_FILE"
    info "使用本地 CAB: $CAB_FILE"
    cp "$CAB_FILE" "$CAB_DOWNLOADED"
else
    info "正在下载 Intel 音频驱动包（约 102 MB）..."
    curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 \
        -A "Mozilla/5.0" -o "$CAB_DOWNLOADED" "$CAB_URL" \
        || die "下载失败。可手动从 Microsoft Update Catalog 搜索 INTELAUDIO\\DSP_CTLR_DEV_A0C8 下载 CAB，再用 --cab 指定。"
fi

actual_cab_sha="$(sha256sum "$CAB_DOWNLOADED" | awk '{print $1}')"
if [[ -z "$CAB_FILE" && "$actual_cab_sha" != "$CAB_SHA256" ]]; then
    die "CAB SHA-256 不匹配！期望 ${CAB_SHA256}，实际 ${actual_cab_sha}"
fi

info "解包驱动包..."
mkdir -p "$EXTRACT_DIR"
7z x -y -o"$EXTRACT_DIR" "$CAB_DOWNLOADED" >/dev/null || die "7z 解包 CAB 失败"

FW_FILE=""
for rel in \
    "Fw/dsp_fw_tgl_release.bin" \
    "IntelSST/Fw/dsp_fw_release.bin" \
    "Fw/dsp_fw_release.bin"; do
    if [[ -f "${EXTRACT_DIR}/${rel}" ]]; then
        FW_FILE="${EXTRACT_DIR}/${rel}"
        break
    fi
done

if [[ -z "$FW_FILE" ]]; then
    FW_FILE="$(find "$EXTRACT_DIR" -type f -name 'dsp_fw_tgl_release.bin' -print -quit 2>/dev/null || true)"
fi
if [[ -z "$FW_FILE" ]]; then
    FW_FILE="$(find "$EXTRACT_DIR" -type f -name 'dsp_fw_release.bin' -print -quit 2>/dev/null || true)"
fi
[[ -n "$FW_FILE" ]] || die "驱动包中找不到 Tiger Lake AVS 固件（dsp_fw_tgl_release.bin / dsp_fw_release.bin）"

FW_VERSION="$(validate_firmware "$FW_FILE")" || die "提取出的固件未通过校验: $FW_FILE"
actual_fw_sha="$(sha256sum "$FW_FILE" | awk '{print $1}')"

# 默认下载的是已固定哈希的 CAB；若提取出的固件哈希不符，说明路径/内容异常，拒绝安装。
if [[ -z "$CAB_FILE" && "$actual_fw_sha" != "$FW_SHA256" ]]; then
    die "固件 SHA-256 与已验证版本不符！期望 ${FW_SHA256}，实际 ${actual_fw_sha}"
fi

if [[ "$actual_fw_sha" != "$FW_SHA256" ]]; then
    echo "注意: 该固件的 SHA-256（${actual_fw_sha}）与已验证版本不同，但版本号 ${FW_VERSION} 满足要求。" >&2
fi

info "固件校验通过: 版本 ${FW_VERSION}，SHA-256 ${actual_fw_sha}"
mkdir -p "$(dirname "$OUT")"
install -m 0644 "$FW_FILE" "$OUT"
info "已保存到: $OUT"
