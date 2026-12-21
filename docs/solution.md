# 修复思路与实现细节

## 1. 方案选择

根因是 SOF 误匹配 ACPI 幽灵 ES8336，而硬件实际是 **HDA Conexant SN6140 + DSP DMIC**。
可选方案对比：

| 方案 | 做法 | 输出 | 内置 DMIC | 评价 |
| --- | --- | --- | --- | --- |
| 给 SOF 补 topology 链接 | 伪造 `sof-tgl-es8336-dmic2ch.tplg` | 仍失败 | 无 | 无真实 ES8336/I2C2，不可行 |
| 传统 HDA | `options snd-intel-dspcfg dsp_driver=1` | 可用 | **不可用** | 最小改动备选方案 |
| 内核补丁 | 改 `soc-acpi-intel-tgl-match.c` 跳过该条目，走 SOF | 可用（需自编内核） | 可用 | 维护成本高 |
| **AVS** | `dsp_driver=4` + 提取 Tiger Lake AVS 基础固件 | 可用 | **可用** | 不改内核，推荐 |

本方案选择 **AVS（`snd_soc_avs`）**，原因：

- 内核原生自带驱动，无需编译内核；
- 按总线独立注册 `avs_dmic`、`avs_hdaudio`，彻底绕开 `sof-essx8336`；
- 同时驱动 HDA 模拟输出与 DSP 数字麦克风；
- 通用 AVS topology 文件已在上游固件中，只需补一个 Tiger Lake 基础固件。

## 2. 固件来源与要求

Linux 内核 AVS 驱动对 Tiger Lake 的最低固件版本要求为
`10.29.0.5646`（见 `sound/soc/intel/avs/core.c` 中 `AVS_TGL_BASED_SPEC(tgl, 29)`）。

本机使用的固件：

| 项目 | 值 |
| --- | --- |
| 来源 | Microsoft Update Catalog，`Intel(R) Corporation System Driver Update (10.29.0.12635)` |
| 搜索关键字 | `INTELAUDIO\DSP_CTLR_DEV_A0C8` |
| CAB SHA-256 | `5a72a9b297e7ed8c81bd23ed5a5e33643a7d91331779874ced2b166a49982153` |
| 包内路径 | `Fw/dsp_fw_tgl_release.bin` |
| 固件版本 | `10.29.0.12344` |
| 固件大小 | 669,828 字节 |
| 固件 SHA-256 | `b7f8dcf95f740aac0a8573016d62d8d5abee1944cb87553d6959a74d762c176c` |
| 安装路径 | `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin` |

其他可用来源（任选其一，版本 ≥ `10.29.0.5646`）：

- 华为官方 Windows 驱动包 `HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip`，
  解包后 `payload/IntelSST/Fw/dsp_fw_release.bin`（版本 `10.29.0.6313`）。
- Windows 双系统：直接复制 `C:\Windows\System32\DriverStore\FileRepository\intcoed.inf_*\...`
  （或 `Fw/dsp_fw_tgl_release.bin`）中的固件。
- 新版多平台驱动包把文件命名为 `Fw/dsp_fw_tgl_release.bin`，同样改名为
  `dsp_basefw.bin` 安装即可。

`scripts/fetch-firmware.sh` 已把本机验证过的微软更新目录 CAB 直链、哈希和
解包逻辑固化，自动提取并校验版本；也可以 `--cab` 指定本地 CAB，或用
`scripts/install.sh --firmware PATH` 指定自己提取的固件。

## 3. 安装步骤

`scripts/install.sh` 按以下顺序执行：

1. **冲突检查**：扫描 `/etc/modprobe.d/*.conf`、`/etc/default/grub`、
   `/etc/kernel/cmdline`、`/proc/cmdline` 中其它 `dsp_driver` 设置，
   避免与 `dsp_driver=4` 冲突。若发现冲突，默认中止并提示先清理。
2. **准备固件**：按 `--firmware` → 项目 `firmware/dsp_basefw.bin` →
   已安装的 `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin` → 自动下载
   的顺序寻找；校验 `$AE1` 头部、文件大小、ADSPFW 清单版本。
3. **安装固件**：复制到
   `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin`（权限 0644）；
   若目标已存在且内容不同，先备份为 `.bak.<时间戳>`。
4. **写 modprobe 配置**：写入 `/etc/modprobe.d/sound.conf`：
   ```text
   # Managed by matebook-bode-wxx9-audio-fix
   options snd-intel-dspcfg dsp_driver=4
   ```
   若原本已有非本脚本管理的 `sound.conf`，会先备份。
5. **重建 initramfs**：按发行版自动选择
   `dracut -f --regenerate-all -p` / `mkinitcpio -P` /
   `update-initramfs -u -k all`。
6. **设置 DMIC 增益**：如果运行脚本时 AVS 声卡已经存在（例如重跑），
   自动执行 `amixer -c DMIC sset DMIC 100%` 和 `alsactl store`；
   首次安装时还没重启，会提示重启后执行。

然后重启，使新配置生效。

## 4. 重启后的必需设置

### 4.1 内置麦克风增益

AVS 的 `DMIC` 硬件控件默认值是 `0`，表现为录音文件全是静音数据：

```bash
sudo amixer -c DMIC set DMIC 100%
sudo alsactl store
```

说明：

- `DMIC` 控件范围为 `0 - 2147483647`，实测增益在 100% 时才能正常录到声音。
- Fedora 默认存在 `/etc/alsa/state-daemon.conf`，启用了 `alsa-state.service`
  和 udev 的 `alsactl nrestore` 规则；保存到
  `/var/lib/alsa/asound.state` 后，每次声卡注册时自动恢复。
- 其它发行版若没有 ALSA 状态守护进程，可使用发行版对应的
  `alsa-restore` 机制或把这两条命令加入开机脚本。

### 4.2 选择默认设备

在桌面环境声音设置或 `wpctl status` 中：

- 输出：`AVS HD-Audio`（PipeWire 节点 `alsa_output.platform-avs_hdaudio.4.auto.stereo-fallback`）
- 输入：`AVS DMIC`（PipeWire 节点 `alsa_input.platform-avs_dmic.3.auto.stereo-fallback`）

系统通常会自动把模拟 HDA 设为默认输出、把 DMIC 设为默认输入；
`scripts/verify-audio.sh` 会检查这两个默认值。

## 5. 预期日志

AVS 正常加载时会看到类似日志：

```text
snd_soc_avs 0000:00:1f.3: snd_intel_dsp_find_config: no valid SSP found for HID ESSX8336, skipped
snd_soc_avs 0000:00:1f.3: bound 0000:00:02.0 (ops intel_audio_component_bind_ops [i915])
snd_hda_codec_conexant hdaudioB0D0: SN6140: BIOS auto-probing.
snd_soc_avs 0000:00:1f.3: Direct firmware load for intel/avs/hda-14f11f87-tplg.bin failed with error -2
avs_hdaudio avs_hdaudio.4.auto: trying to load fallback topology hda-generic-tplg.bin
```

- `no valid SSP found ... skipped` 是 `snd-intel-dspcfg` 的通用检查，不影响 AVS。
- AVS 平台设备注册顺序不固定，重启后声卡序号可能从 `PROBE=0` 变为
  `HDAudio=0`，但 card ID（`HDAudio`/`DMIC`/`HDMI`）不变，按 ID 操作即可。
- `hda-14f11f87-tplg.bin` 不存在、回退到 `hda-generic-tplg.bin` 是**预期行为**，
  通用 topology 是上游固件自带的。
- HDMI 同理回退到 `hda-8086-generic-tplg.bin`。

## 6. 本次在线验证方式（了解即可）

为了不中断会话，本次除写入持久配置外，还在运行中的系统上做了在线切换验证：

1. 停止用户级 PipeWire / WirePlumber 服务；
2. 将 `0000:00:1f.3` 从 `sof-audio-pci-intel-tgl` 解绑，卸载 SOF 相关模块，
   重新加载 `snd_intel_dspcfg`（读取新配置得到 `dsp_driver=4`）与 `snd_soc_avs`；
3. 模块自动重新绑定后注册出 4 张 AVS 声卡；
4. 重新启动 PipeWire / WirePlumber 并完成播放、录音验证。

普通用户**不需要**这样操作，执行 `scripts/install.sh` 后直接重启即可。
在线切换只用于证明配置和固件有效；正常路径仍是“安装 + 重启”。

## 7. 备选方案与回滚

- 只要扬声器/耳机、不需要内置麦克风：`dsp_driver=1`（传统 HDA）。
- 回滚完整方案：`sudo bash scripts/rollback.sh && sudo reboot`。

## 8. 参考

- Akira's Blog（同型号 `BoDE-WXX9` / Conexant SN6140 的完整分析）：
  - https://akiralyu.com/posts/linux-matebook-sound-fix/
  - https://akiralyu.com/en/posts/linux-matebook-sound-fix/
- thesofproject/linux issues：
  - https://github.com/thesofproject/linux/issues/4814
  - https://github.com/thesofproject/linux/issues/4111
  - https://github.com/thesofproject/linux/issues/4755
- 内核源码：`sound/soc/intel/avs/core.c`、`loader.c`、
  `sound/soc/intel/common/soc-acpi-intel-tgl-match.c`
