# 华为 MateBook BoDE-WXX9 Linux 声卡修复

修复华为 MateBook（DMI `BoDE-WXX9`，Tiger Lake + Conexant SN6140）在 Linux 下
**声卡不被识别 / 没有声音 / 内置麦克风不可用** 的问题。

在不修改内核、不重编译驱动的条件下，通过内核自带的 **AVS（`snd_soc_avs`）** 驱动
同时恢复：

- 扬声器与 3.5mm 耳机输出（HDA 模拟输出）
- HDMI 音频输出
- 内置数字麦克风（DMIC）录音
- 3.5mm 模拟耳麦输入

## 适用硬件（先确认）

| 项目 | 本机实测值 |
| --- | --- |
| 机型 | 华为 MateBook 14/15 2022 系列（DMI 产品名 `BoDE-WXX9`） |
| 主板 | `BoDE-WXX9-PCB-B2`（同系列 `PCB-B3` 同样适用） |
| 音频 PCI 控制器 | Intel Tiger Lake-LP，`00:1f.3`，`8086:a0c8`，子系统 `152d:1371` |
| 实际 HDA 编解码器 | Conexant SN6140，`14f1:1f87`（HDA 子系统 `152d:1373`） |
| 内置麦克风 | PCH 上的 2 路 PDM DMIC（NHLT 报告） |
| 测试系统 | Fedora 45，在线配置时内核 `7.2.11-300.fc45.x86_64`；重启后验证内核 `7.3.9-300.fc45.x86_64` |

检查命令：

```bash
grep -E 'product|board|bios' /sys/class/dmi/id/{product_name,board_name,bios_version} 2>/dev/null
lspci -nnk | grep -A3 -i audio
```

如果音频 PCI ID 不是 `8086:a0c8`，或不是 `BoDE-WXX9` 主板，请先对照
[docs/root-cause.md](docs/root-cause.md) 确认根因，不要直接套用。

## 问题现象

```text
$ cat /proc/asound/cards
--- no soundcards ---
```

内核日志中出现：

```text
snd_intel_dsp_find_config: no valid SSP found for HID ESSX8336, skipped
Digital mics found on Skylake+ platform, using SOF driver
Topology file: intel/sof-tplg/sof-tgl-es8336-dmic2ch.tplg
SOF firmware and/or topology file not found.
error: sof_probe_work failed err: -2
```

简要原因：主板 ACPI 表里有一个**幽灵 `ESSX8336` 设备**，内核因此错误选择了
`sof-essx8336` 方案并请求不存在的 topology；实际 codec 是 HDA 总线上的
Conexant SN6140，内置麦克风是挂在 DSP 上的 DMIC。详细分析见
[docs/root-cause.md](docs/root-cause.md)。

## 快速开始

### 1. 获取固件

项目**不直接分发 Intel 专有固件二进制**。推荐用脚本从微软更新目录自动下载
Intel 官方驱动包并提取（约 102 MB，脚本会校验 SHA-256 和固件版本）：

```bash
bash scripts/fetch-firmware.sh
```

也可以跳过这一步，直接运行 `install.sh`，它会自动调用上述脚本。

<details>
<summary>离线 / 手动获取固件</summary>

- 在 [Microsoft Update Catalog](https://www.catalog.update.microsoft.com/)
  搜索 `INTELAUDIO\DSP_CTLR_DEV_A0C8`，下载适用于
  `Intel(R) Corporation System Driver Update (10.29.0.12635)` 的 CAB，
  解包后取 `Fw/dsp_fw_tgl_release.bin`。
- 或从华为官网下载 `HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip`，
  逐层解包（内层 ZIP → NSIS exe → exe），取
  `payload/IntelSST/Fw/dsp_fw_release.bin`。

拿到文件后安装：

```bash
sudo bash scripts/install.sh --firmware /path/to/dsp_fw_release.bin
```

固件要求：Tiger Lake AVS 基础固件，版本 ≥ `10.29.0.5646`；
本脚本默认提取的版本为 `10.29.0.12344`。

</details>

### 2. 安装修复

```bash
sudo bash scripts/install.sh
```

脚本会：

1. 检查是否已有冲突的 `dsp_driver` 配置（`/etc/modprobe.d/`、GRUB、内核命令行）；
2. 安装固件到 `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin`；
3. 写入 `/etc/modprobe.d/sound.conf`：
   ```text
   options snd-intel-dspcfg dsp_driver=4
   ```
4. 自动重建 initramfs（支持 `dracut` / `mkinitcpio` / `update-initramfs`）；
5. 如果当前已有 DMIC 声卡，则顺便把增益设为 100% 并保存。

### 3. 重启并验证

```bash
sudo reboot
```

重启后：

```bash
bash scripts/verify-audio.sh          # 快速状态检查
bash scripts/verify-audio.sh --test   # 播放 + 录音实际测试
```

应该看到：

```text
 0 [PROBE          ]: avs_probe_mb - AVS PROBE
 1 [DMIC           ]: avs_dmic - AVS DMIC
 2 [HDAudio        ]: avs_hdaudio - AVS HD-Audio
 3 [HDMI           ]: avs_hdaudio - AVS HDMI
```

> 声卡数字序号可能随设备注册顺序变化（重启后实测变为 HDAudio=0、DMIC=1），
> 请认准名称/ID（`HDAudio`、`DMIC`、`HDMI`）或 PipeWire 节点名，不要硬编码 card 序号。

在桌面声音设置或 `wpctl status` 中：

- 输出选择 **AVS HD-Audio**
- 输入选择 **AVS DMIC**

如果重启后录音无声，执行一次：

```bash
sudo amixer -c DMIC set DMIC 100%
sudo alsactl store
```

（`verify-audio.sh --test` 会直接检测 DMIC 录音是否全为 0。）

## 项目结构

```text
matebook-bode-wxx9-audio-fix/
├── README.md
├── docs/
│   ├── root-cause.md      # 问题所在：日志、ACPI 幽灵设备、硬件真相
│   ├── solution.md        # 修复思路：为什么选 AVS、固件来源、步骤
│   └── verification.md    # 本机验证记录、预期输出、故障排查
├── scripts/
│   ├── fetch-firmware.sh  # 自动下载并提取 Tiger Lake AVS 基础固件
│   ├── install.sh         # 主修复脚本（安装固件 + 写配置 + 重建 initramfs）
│   ├── verify-audio.sh    # 检查声卡/增益/PipeWire，可选实际播放录音测试
│   └── rollback.sh        # 回滚修复
├── firmware/
│   └── README.md          # 固件来源、校验值、授权说明
└── .gitignore             # 忽略下载的固件/CAB，避免误提交
```

## 备选方案：只要扬声器和耳机（不推荐）

如果暂时无法获取固件，可以把 `dsp_driver` 设为 `1` 使用传统 HDA 驱动：

```bash
echo 'options snd-intel-dspcfg dsp_driver=1' | sudo tee /etc/modprobe.d/sound.conf
sudo dracut -f --regenerate-all   # 其他发行版使用对应 initramfs 工具
sudo reboot
```

扬声器和耳机可用，但 **内置 DMIC 麦克风不可用**（DSP 未启用），只能用
3.5mm 模拟耳麦。详见 [docs/solution.md](docs/solution.md)。

## 回滚

```bash
sudo bash scripts/rollback.sh
sudo reboot
```

脚本会备份并移走 `/etc/modprobe.d/sound.conf`，删除安装的固件，并重建
initramfs。可加 `--keep-firmware` 保留固件，或 `--purge-state` 同时移走
ALSA 状态文件。

## 依赖

- `bash`、`coreutils`、`curl`、`7z`（下载固件用；Fedora: `7zip`，
  Debian/Ubuntu: `p7zip-full`，Arch: `7zip`）
- `alsa-utils`（`amixer`、`alsactl`、`aplay`、`arecord`、`speaker-test`）
- `pipewire` + `wireplumber`（可选，用于桌面默认设备检查）
- `python3`（可选，用于校验固件版本、分析录音是否非零）

## 参考

- Akira's Blog：修复 Linux 下华为 MateBook 的音频问题
  - 中文：https://akiralyu.com/posts/linux-matebook-sound-fix/
  - 英文：https://akiralyu.com/en/posts/linux-matebook-sound-fix/
- thesofproject/linux issue #4814：https://github.com/thesofproject/linux/issues/4814
- Linux 内核 `sound/soc/intel/avs/`（`core.c`、`loader.c`）
- Microsoft Update Catalog：https://www.catalog.update.microsoft.com/

## 声明

本项目的脚本和文档按现状提供，已在一台 Fedora 45 的 BoDE-WXX9 上验证。
不同批次/BIOS 的 MateBook 硬件可能不同，操作前请核对 DMI、PCI ID 与 codec，
并自行承担修改系统配置的风险。Intel 固件二进制来自 Intel 官方 Windows 驱动包，
本项目不直接分发该二进制；请遵守其原始许可。发布或再分发前请自行补充合适的
开源许可证（如 MIT）。
