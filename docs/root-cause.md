# 问题所在：为什么这台 MateBook 在 Linux 下没有声卡

## 1. 现象与日志

测试机型：华为 MateBook（DMI 产品 `BoDE-WXX9`，版本 `M1010`，主板
`BoDE-WXX9-PCB-B2`，BIOS `1.20`），音频 PCI 设备
`00:1f.3` = `8086:a0c8`（子系统 `152d:1371`）。

修复前：

```text
$ cat /proc/asound/cards
--- no soundcards ---

$ aplay -l
aplay: device_list:274: no soundcards found...

$ ls -l /sys/bus/pci/devices/0000:00:1f.3/driver
... -> ../../../bus/pci/drivers/sof-audio-pci-intel-tgl

$ cat /sys/bus/hdaudio/devices/   # 空
```

内核日志（`journalctl -k -b`）关键行：

```text
snd_intel_dsp_find_config: no valid SSP found for HID ESSX8336, skipped
Digital mics found on Skylake+ platform, using SOF driver
DMICs detected in NHLT tables: 2
hda codecs found, mask 5
Firmware file: intel/sof/sof-tgl.ri
Topology file: intel/sof-tplg/sof-tgl-es8336-dmic2ch.tplg
SOF firmware and/or topology file not found.
error: sof_probe_work failed err: -2
```

系统并非缺少 SOF 固件：`alsa-sof-firmware` 已安装，
`/usr/lib/firmware/intel/sof/sof-tgl.ri.xz` 存在；问题出在**匹配到了错误的声卡方案**。

## 2. ACPI 里的幽灵 ES8336

反编译 ACPI DSDT 可以看到：

```asl
\_SB_.PC00.I2C2.ESSX
    Name (_HID, "ESSX8336")
    Name (_CID, "ESSX8336")
    Method (_STA, 0, NotSerialized) { Return (0x0F) }
```

`_STA` 被硬编码为 `0x0F`，向内核声明“设备存在且正常”；因此
`/sys/bus/acpi/devices/ESSX8336:00` 确实存在。但检查硬件拓扑会发现：

- 它的父控制器 `\_SB_.PC00.I2C2` 没有 `physical_node`，也没有驱动；
- `lspci` 只有 `00:15.0`（I2C #0），**没有 `00:15.2`（I2C #2）**；
- `i2c-0` 上只有触控板 `GXTP7863:00`，没有 ES8336；
- `ESSX8336:00` 没有绑定任何驱动，也没有对应的 I2C 客户端。

也就是说，ACPI 表描述了一个**主板上并不存在的 Everest ES8336 codec**。

## 3. 内核为什么加载失败

1. `snd-intel-dspcfg` 在自动模式（`dsp_driver=0`）下检测到 NHLT 中有 2 路 DMIC，
   于是优先选择 SOF（`snd_sof_pci`）。
2. Tiger Lake 的 SOF 匹配表（`sound/soc/intel/common/soc-acpi-intel-tgl-match.c`）
   先命中 `sof-essx8336`。
3. 由于 NHLT 中没有有效的 I2S/SSP 端点（`i2s_link_mask=0`），
   `snd_intel_dsp_find_config: no valid SSP found for HID ESSX8336, skipped`，
   内核不会给 machine driver 追加 `-sspN` 后缀，最终请求：

   ```text
   intel/sof-tplg/sof-tgl-es8336-dmic2ch.tplg
   ```

4. 本机 `/usr/lib/firmware/intel/sof-tplg/` 里只有
   `sof-tgl-es8336-dmic2ch-ssp{0,1,2}.tplg.xz`，**没有**被请求的无后缀文件，
   于是 SOF probe 失败：`error: sof_probe_work failed err: -2`。
5. SOF 失败后，HDA 总线上的真实 codec 未完成枚举（修复前
   `/sys/bus/hdaudio/devices/` 为空），最终整个系统没有任何声卡。

### 为什么“造一个符号链接”不能解决

把 `sof-tgl-es8336-dmic2ch.tplg` 链接到某个 `-sspN` 文件只能骗过文件名检查。
`sof-essx8336` machine driver 需要真实的 ES8336 I2C codec（以及 I2C2 控制器），
而本机既没有 `00:15.2` 控制器，也没有 ES8336 芯片，仍然无法 probe 或无法出声。
必须换一条不依赖幽灵 ES8336 的驱动路径。

## 4. 硬件真相：SN6140 + PDM DMIC

这台机器的音频由两部分组成：

| 部件 | 总线 | 说明 |
| --- | --- | --- |
| Conexant SN6140（`14f1:1f87`） | HDA | 扬声器、3.5mm 耳机、模拟耳麦输入 |
| 2 路 PDM DMIC | Intel DSP | 内置数字麦克风阵列，由 NHLT 报告 |

- 模拟 codec 不在 I2C 上，而在 HDA 总线上；使用 AVS 后内核日志显示
  `snd_hda_codec_conexant hdaudioB0D0: SN6140: BIOS auto-probing`
  （HDA 子系统 `152d:1373`）。
- 内置麦克风是直接接到 PCH 的 PDM DMIC，必须由 Intel 音频 DSP 驱动。

## 5. 为什么 `dsp_driver=1` 只能修好一半

| `dsp_driver` | 驱动 | 结果 |
| --- | --- | --- |
| `0`（auto）/ `3` | SOF | 错误匹配 ES8336，探测失败，无声卡 |
| `1` | 传统 HDA（`snd_hda_intel`） | SN6140 工作，扬声器/耳机/模拟耳麦可用；DSP 未启用，内置 DMIC 无声 |
| `4` | AVS（`snd_soc_avs`） | 绕过 SOF 的 ES8336 匹配；HDA 与 DSP DMIC 同时工作（需安装基础固件） |

传统 HDA 驱动只控制 HDA 总线上的 SN6140，无法驱动挂在 DSP PDM 接口上的内置
DMIC。因此想同时恢复扬声器和内置麦克风，需要走 AVS。

## 6. 为什么 AVS 可以绕过问题

AVS 驱动（`sound/soc/intel/avs/`）按总线拆分设备，不依赖 `sof-essx8336` 匹配表：

- 注册独立的 `avs_dmic`（DSP 数字麦克风）
- 注册独立的 `avs_hdaudio`（HDA 模拟 codec）
- 注册独立的 `avs_hdaudio`（HDMI/DP）

它读取的是 `intel/avs/tgl/dsp_basefw.bin` 基础固件，再加载到
`hda-generic-tplg.bin` / `hda-8086-generic-tplg.bin` 等通用 topology；
这些文件已包含在 `linux-firmware-intel` 中。唯一缺失的是 Tiger Lake 的
AVS 基础固件，需要从 Intel Windows 驱动包提取，见
[solution.md](solution.md)。

## 7. 与同型号机器的差异

同一 `BoDE-WXX9` 系列存在不同主板批次（例如 `PCB-B2` 与 `PCB-B3`），
以及不同出厂 BIOS。只要满足：

- 音频 PCI 设备为 `8086:a0c8`
- 实际 codec 为 Conexant SN6140
- ACPI 存在幽灵 ES8336 / SOF 请求 `sof-tgl-es8336-dmic2ch.tplg`

修复方案相同。其他型号或批次请先用日志确认，不要盲目套用。
