# 固件说明

本项目**不随仓库分发** Intel 专有 AVS 基础固件二进制。请使用脚本自动获取：

```bash
bash scripts/fetch-firmware.sh
```

脚本会从 Microsoft Update Catalog 下载 Intel 官方 Windows 驱动包（约 102 MB），
校验 CAB 与提取出的固件 SHA-256，并将固件保存为：

```text
firmware/dsp_basefw.bin
```

安装脚本 `scripts/install.sh` 会自动使用该文件，或按需调用
`fetch-firmware.sh` 下载到临时目录。

## 已验证版本

| 项目 | 值 |
| --- | --- |
| 驱动包 | Microsoft Update Catalog：`Intel(R) Corporation System Driver Update (10.29.0.12635)` |
| 搜索关键字 | `INTELAUDIO\DSP_CTLR_DEV_A0C8` |
| CAB 直链 | 见 `scripts/fetch-firmware.sh` 中的 `CAB_URL` |
| CAB SHA-256 | `5a72a9b297e7ed8c81bd23ed5a5e33643a7d91331779874ced2b166a49982153` |
| 包内路径 | `Fw/dsp_fw_tgl_release.bin` |
| 固件版本 | `10.29.0.12344`（内核要求 ≥ `10.29.0.5646`） |
| 固件大小 | 669,828 字节 |
| 固件 SHA-256 | `b7f8dcf95f740aac0a8573016d62d8d5abee1944cb87553d6959a74d762c176c` |
| 系统安装路径 | `/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin` |

## 其他来源

- **华为官方驱动包**：`HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip`。
  该包为嵌套压缩包 + 两层 NSIS 安装程序，可用 `7z` 逐层解包，取
  `payload/IntelSST/Fw/dsp_fw_release.bin`（版本 `10.29.0.6313`）。
  然后：
  ```bash
  sudo bash scripts/install.sh --firmware /path/to/dsp_fw_release.bin
  ```
- **Windows 双系统 / DriverStore**：复制
  `C:\Windows\System32\DriverStore\FileRepository\intcoed.inf_*\...` 中对应的
  `Fw/dsp_fw_tgl_release.bin`（或旧版 `IntelSST/Fw/dsp_fw_release.bin`）。
- **微软更新目录手动下载**：搜索 `INTELAUDIO\DSP_CTLR_DEV_A0C8`，下载 CAB 后：
  ```bash
  bash scripts/fetch-firmware.sh --cab /path/to/downloaded.cab --force
  ```
  注意：手动用 `--cab` 时脚本不强制 CAB 哈希，但仍会校验固件头部、大小和版本；
  若固件哈希与已验证版本不同会给出提示。

## 许可提示

固件二进制由 Intel 编译和签名，版权归 Intel 及其许可方所有。本项目仅提供
获取与安装脚本，不包含固件本身；再分发或使用请遵守原始驱动包的许可条款。
