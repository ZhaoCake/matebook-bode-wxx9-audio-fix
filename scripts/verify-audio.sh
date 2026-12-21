#!/usr/bin/env bash
# 验证 MateBook BoDE-WXX9 的 AVS 声卡、DMIC 增益与 PipeWire 默认设备。
# 用法: bash scripts/verify-audio.sh [--test]
#   --test  额外执行一次扬声器播放测试和内置麦克风录音测试
set -u
export LC_ALL=C

RUN_TESTS=0
for arg in "$@"; do
    case "$arg" in
        --test) RUN_TESTS=1 ;;
        -h|--help)
            echo "用法: bash $(basename "$0") [--test]"
            exit 0 ;;
        *)
            echo "未知参数: $arg（使用 --help 查看帮助）" >&2
            exit 2 ;;
    esac
done

PASS=0
FAIL=0
WARN=0

ok()   { printf '  [ OK ] %s\n' "$*"; PASS=$((PASS + 1)); }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  [WARN] %s\n' "$*"; WARN=$((WARN + 1)); }

echo "== 1. ALSA 声卡 =="
CARDS="$(cat /proc/asound/cards 2>/dev/null || true)"
echo "$CARDS" | sed 's/^/  /'
for name in "AVS DMIC" "AVS HD-Audio"; do
    if grep -qF "$name" <<<"$CARDS"; then
        ok "已注册声卡: $name"
    else
        bad "未找到声卡: $name（请确认已按修复流程安装并重启）"
    fi
done

echo
echo "== 2. 驱动与参数 =="
if [[ -r /sys/module/snd_intel_dspcfg/parameters/dsp_driver ]]; then
    val="$(cat /sys/module/snd_intel_dspcfg/parameters/dsp_driver)"
    if [[ "$val" == "4" ]]; then
        ok "dsp_driver = 4 (AVS)"
    else
        bad "dsp_driver = ${val}，期望 4；检查 /etc/modprobe.d/sound.conf 后重启"
    fi
else
    bad "找不到 snd_intel_dspcfg 参数（模块未加载？）"
fi

if lsmod 2>/dev/null | grep -q '^snd_soc_avs'; then
    ok "snd_soc_avs 模块已加载"
else
    bad "snd_soc_avs 模块未加载"
fi

if [[ -L /sys/bus/pci/devices/0000:00:1f.3/driver ]]; then
    drv="$(basename "$(readlink -f /sys/bus/pci/devices/0000:00:1f.3/driver)")"
    if [[ "$drv" == "snd_soc_avs" ]]; then
        ok "PCI 00:1f.3 已绑定 snd_soc_avs"
    else
        bad "PCI 00:1f.3 当前绑定 ${drv}，期望 snd_soc_avs"
    fi
else
    bad "PCI 00:1f.3 没有绑定驱动"
fi

echo
echo "== 3. 播放/录音设备 =="
if command -v aplay >/dev/null 2>&1; then
    if aplay -l 2>/dev/null | grep -q 'AVS HD-Audio'; then
        ok "aplay 可见 AVS HD-Audio"
    else
        bad "aplay 看不到 AVS HD-Audio"
    fi
else
    warn "未安装 aplay（alsa-utils）"
fi

if command -v arecord >/dev/null 2>&1; then
    if arecord -l 2>/dev/null | grep -q 'AVS DMIC'; then
        ok "arecord 可见 AVS DMIC"
    else
        bad "arecord 看不到 AVS DMIC"
    fi
else
    warn "未安装 arecord（alsa-utils）"
fi

echo
echo "== 4. 内置麦克风增益 =="
if command -v amixer >/dev/null 2>&1; then
    if dmix="$(amixer -c DMIC sget DMIC 2>/dev/null)"; then
        if grep -q '\[100%\]' <<<"$dmix"; then
            ok "DMIC 增益为 100%"
        else
            bad "DMIC 增益不是 100%；请运行: sudo amixer -c DMIC set DMIC 100% && sudo alsactl store"
        fi
    else
        bad "无法读取 DMIC 控件（声卡未就绪？）"
    fi
else
    warn "未安装 amixer（alsa-utils）"
fi

echo
echo "== 5. PipeWire 默认设备 =="
if command -v pactl >/dev/null 2>&1; then
    sink="$(pactl get-default-sink 2>/dev/null || true)"
    source="$(pactl get-default-source 2>/dev/null || true)"
    if [[ "$sink" == *avs_hdaudio* ]]; then
        ok "默认输出: ${sink}"
    else
        warn "默认输出当前为: ${sink:-<未知>}（可在桌面设置中选择 AVS HD-Audio）"
    fi
    if [[ "$source" == *avs_dmic* ]]; then
        ok "默认输入: ${source}"
    else
        warn "默认输入当前为: ${source:-<未知>}（可在桌面设置中选择 AVS DMIC）"
    fi
else
    warn "pactl 不可用，跳过 PipeWire 默认设备检查"
fi

if [[ $RUN_TESTS -eq 1 ]]; then
    echo
    echo "== 6. 实际播放/录音测试 =="

    echo "  -> 播放测试 (默认输出 / AVS HD-Audio, 440Hz 1 秒)..."
    # 使用 ALSA default（在 PipeWire 环境下会路由到默认 sink）。
    # 直接用 plughw 打开硬件设备在 PipeWire 占用时可能返回 EBUSY。
    if timeout 12 speaker-test -D default -t sine -f 440 -c 2 -l 1 -d 1 >/dev/null 2>&1; then
        ok "扬声器播放测试通过"
    else
        bad "扬声器播放测试失败（若使用 PipeWire，请确认默认输出为 AVS HD-Audio）"
    fi

    echo "  -> 录音测试 (DMIC, 1 秒)..."
    REC_FILE="${TMPDIR:-/tmp}/matebook-verify-dmic-$$.wav"
    if timeout 8 arecord -q -D plughw:CARD=DMIC,DEV=0 -f S16_LE -r 48000 -c 2 -d 1 "$REC_FILE" >/dev/null 2>&1 && [[ -s "$REC_FILE" ]]; then
        if command -v python3 >/dev/null 2>&1; then
            peak="$(python3 - "$REC_FILE" <<'PY' 2>/dev/null || echo 0
import struct
import sys
import wave

w = wave.open(sys.argv[1], "rb")
data = w.readframes(w.getnframes())
samples = struct.unpack("<%dh" % (len(data) // 2), data)
print(max((abs(x) for x in samples), default=0))
PY
)"
            if [[ "${peak:-0}" -gt 0 ]]; then
                ok "内置麦克风录到非零音频数据（峰值 ${peak}）"
            else
                bad "录音数据全为 0；请检查 DMIC 增益是否为 100%，并确认环境有声音"
            fi
        else
            ok "录音文件已生成（未安装 python3，跳过非零检测）"
        fi
    else
        bad "DMIC 录音测试失败"
    fi
    rm -f "$REC_FILE"
fi

echo
echo "== 结果: 通过 ${PASS} 项，失败 ${FAIL} 项，警告 ${WARN} 项 =="
if [[ $FAIL -gt 0 ]]; then
    exit 1
fi
echo "系统已就绪：输出选择 AVS HD-Audio，输入选择 AVS DMIC。"
