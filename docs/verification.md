# 验证记录与故障排查

## 1. 测试环境

| 项目 | 值 |
| --- | --- |
| 发行版 | Fedora 45（Sway 桌面） |
| 运行内核 | `7.2.11-300.fc45.x86_64`（在线配置时）；重启后为 `7.3.9-300.fc45.x86_64` |
| 同时安装的内核 | `7.2.11` 与 `7.3.9`（均已一并重建 initramfs） |
| 机型 | `BoDE-WXX9` / 主板 `BoDE-WXX9-PCB-B2` / BIOS `1.20` |
| 音频 PCI | `8086:a0c8`（`152d:1371`） |
| codec | Conexant SN6140（`14f1:1f87`） |
| 日期 | 2026-12-21 |

> 验证状态：**已完成在线切换与重启持久性验证**。
> 1. 写入持久配置后，先在当前运行系统上在线切换到 AVS 验证了声卡注册、播放与录音；
> 2. 随后于 2026-12-21 14:21 重启进入 `7.3.9-300.fc45.x86_64`，确认
>    `/etc/modprobe.d/sound.conf` 与固件自动生效，`DMIC` 增益 100% 和 PipeWire
>    默认设备均自动恢复，并再次通过 PipeWire 播放/录音测试。
>
> 日常检查可直接运行 `bash scripts/verify-audio.sh --test`。

## 2. 声卡注册

```text
$ cat /proc/asound/cards   # 在线切换后（重启后声卡序号可能变化）
 0 [PROBE          ]: avs_probe_mb - AVS PROBE
                      AVS PROBE
 1 [DMIC           ]: avs_dmic - AVS DMIC
                      AVS DMIC
 2 [HDAudio        ]: avs_hdaudio - AVS HD-Audio
                      AVS HD-Audio
 3 [HDMI           ]: avs_hdaudio - AVS HDMI
                      AVS HDMI

$ cat /proc/asound/cards   # 重启进入 7.3.9 后，序号重排但设备相同
 0 [HDAudio        ]: avs_hdaudio - AVS HD-Audio
                      AVS HD-Audio
 1 [DMIC           ]: avs_dmic - AVS DMIC
                      AVS DMIC
 2 [PROBE          ]: avs_probe_mb - AVS PROBE
                      AVS PROBE
 3 [HDMI           ]: avs_hdaudio - AVS HDMI
                      AVS HDMI
```

> 注意：AVS 平台设备的注册顺序不固定，声卡序号（card 0/1/2/3）可能变化；
> 请始终使用稳定的 card ID（`HDAudio`、`DMIC`、`HDMI`）或 PipeWire 节点名，
> 不要硬编码数字序号。`scripts/verify-audio.sh` 已按名称匹配。

```text
$ aplay -l
card 2: HDAudio [AVS HD-Audio], device 0: HDAudio Analog (*) []
card 3: HDMI [AVS HDMI], device 0: HDMI1 (*) []
card 3: HDMI [AVS HDMI], device 1: HDMI2 (*) []
card 3: HDMI [AVS HDMI], device 2: HDMI3 (*) []

$ arecord -l
card 1: DMIC [AVS DMIC], device 0: Digital Microphone (*) []
card 2: HDAudio [AVS HD-Audio], device 0: HDAudio Analog (*) []
```

内核日志关键片段：

```text
snd_soc_avs 0000:00:1f.3: bound 0000:00:02.0 (ops intel_audio_component_bind_ops [i915])
snd_hda_codec_conexant hdaudioB0D0: SN6140: BIOS auto-probing.
snd_hda_codec_conexant hdaudioB0D0: autoconfig for SN6140: line_outs=1 (0x17/0x0/0x0/0x0/0x0) type:speaker
snd_hda_codec_conexant hdaudioB0D0:    inputs:
snd_hda_codec_conexant hdaudioB0D0:      Mic=0x19
snd_soc_avs 0000:00:1f.3: Direct firmware load for intel/avs/hda-14f11f87-tplg.bin failed with error -2
avs_hdaudio avs_hdaudio.4.auto: trying to load fallback topology hda-generic-tplg.bin
snd_soc_avs 0000:00:1f.3: Direct firmware load for intel/avs/hda-80862812-tplg.bin failed with error -2
avs_hdaudio avs_hdaudio.5.auto: trying to load fallback topology hda-8086-generic-tplg.bin
```

`trying to load fallback topology` 属于预期行为，不是错误。

## 3. 混合器与 DMIC 增益

```text
$ amixer -c DMIC sget DMIC
Simple mixer control 'DMIC',0
  Capabilities: volume volume-joined
  Playback channels: Mono
  Capture channels: Mono
  Limits: 0 - 2147483647
  Mono: 2147483647 [100%]

$ amixer -c HDAudio scontrols
Simple mixer control 'Master',0
Simple mixer control 'Mic Boost',0
Simple mixer control 'Beep',0
Simple mixer control 'Capture',0
```

对比测试：把 `DMIC` 设为 `0%` 时录音数据全为 0；设为 `100%` 后正常录到非零数据。

## 4. 播放与录音

- ALSA `default` 播放（在 PipeWire 环境下路由到默认 sink）：
  ```bash
  speaker-test -D default -t sine -f 440 -c 2 -l 1 -d 1
  ```
  退出码 `0`。重启后 PipeWire 占用硬件设备时，直接用
  `plughw:CARD=HDAudio,DEV=0` 可能返回 `EBUSY`，属于正常现象；用 `default`
  或通过 PipeWire（`paplay` / `wpctl`）即可。

- PipeWire 播放：
  ```bash
  paplay /usr/share/sounds/alsa/Front_Center.wav
  ```
  重启前后退出码均为 `0`。

- 直接 ALSA 录音（使用稳定 card ID，不依赖数字序号）：
  ```bash
  arecord -D plughw:CARD=DMIC,DEV=0 -f S16_LE -r 48000 -c 2 -d 2 /tmp/dmic.wav
  ```
  在线验证得到 96,000 帧、48 kHz、双声道数据；峰值 14，非零采样 180,146 个。
  重启后 `verify-audio.sh --test` 同样录到非零数据（峰值 91）。

- PipeWire 录音（默认 DMIC source）：
  ```bash
  parecord --file-format=wav --rate=48000 --channels=2 /tmp/pw_dmic.wav
  ```
  在线验证得到 49,152 帧双声道数据；峰值 41，非零采样 82,278 个。
  重启后再次测试得到 49,152 帧；峰值 186，非零采样 90,435 个。

（房间环境安静时峰值较小是正常的，关键是采样非零。）

## 5. PipeWire / WirePlumber

```text
$ pactl get-default-sink
alsa_output.platform-avs_hdaudio.4.auto.stereo-fallback

$ pactl get-default-source
alsa_input.platform-avs_dmic.3.auto.stereo-fallback
```

`wpctl status` 中默认输出（`*`）为 `avs_hdaudio` 的立体声 sink，
默认输入为 `avs_dmic` 的立体声 source。

## 6. 持久化配置

| 文件 | 内容/作用 |
| --- | --- |
| `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin` | Tiger Lake AVS 基础固件，版本 `10.29.0.12344` |
| `/etc/modprobe.d/sound.conf` | `options snd-intel-dspcfg dsp_driver=4` |
| `/var/lib/alsa/asound.state` | 保存了 `DMIC Volume = 2147483647 (100%)` 及各卡状态 |
| `/boot/initramfs-7.2.11-300.fc45.x86_64.img` | 已用 `dracut -f --regenerate-all` 重建 |
| `/boot/initramfs-7.3.9-300.fc45.x86_64.img` | 已用 `dracut -f --regenerate-all` 重建 |

## 7. 重启后检查

```bash
bash scripts/verify-audio.sh
# 或做实际播放/录音测试：
bash scripts/verify-audio.sh --test
```

手动检查命令：

```bash
cat /proc/asound/cards
aplay -l
arecord -l
amixer -c DMIC sget DMIC
wpctl status
journalctl -k -b | grep -iE 'avs|SN6140|conexant|dsp_basefw'
```

## 8. 故障排查

| 现象 | 可能原因与处理 |
| --- | --- |
| 仍显示 `no soundcards` / 仍加载 SOF | 确认 `/etc/modprobe.d/sound.conf` 存在且 `dsp_driver=4`；确认已重建 initramfs 并重启；运行 `cat /sys/module/snd_intel_dspcfg/parameters/dsp_driver` 应为 `4` |
| 声卡注册但日志提示固件加载失败 | 确认 `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin` 存在且可读；重新运行 `fetch-firmware.sh --force` 检查 SHA；确认固件版本 ≥ `10.29.0.5646` |
| `dsp_driver` 仍为 `0` 或 `1` | 检查 `/proc/cmdline` 或 GRUB 中是否有 `snd_intel_dspcfg.dsp_driver=1` 等参数，以及 `/etc/modprobe.d/` 下其他 `dsp_driver` 配置 |
| 有桌面设备但录音全静音 | `sudo amixer -c DMIC set DMIC 100% && sudo alsactl store`；重启后检查 `verify-audio.sh` 的 DMIC 增益项 |
| `speaker-test -D plughw:...` 报 `EBUSY` / 设备忙 | PipeWire 正在占用硬件设备，属正常现象；改用 `speaker-test -D default` 或通过 PipeWire 播放（`paplay` / `wpctl`） |
| 默认输出不是 AVS HD-Audio | 在桌面声音设置选择 `AVS HD-Audio`，或 `wpctl status` 查看节点后用 `wpctl set-default <id>` 设置 |
| 没有 `avs_hdaudio` 声卡但 DMIC 存在 | 检查 BIOS 中音频 codec 是否被识别；查看 `journalctl -k -b` 中 `snd_hda_codec_conexant` 与 `SN6140` 日志 |
| 其他批次的 MateBook | 核对 DMI 与 PCI ID；如果 codec 不是 SN6140 或控制器不是 `8086:a0c8`，需要重新分析 |
