<div align="center">
  <img src="images/logo.svg" width="88" height="88" alt="MicLockd Logo" />
  <h1>MicLockd</h1>
  <p>用于锁定 macOS 默认音频输入设备的菜单栏工具，避免蓝牙耳机因麦克风切换而降级至 HFP/HSP 模式。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-1960FD?style=flat-square" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Swift-SwiftUI-0BC48A?style=flat-square" alt="Swift" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-555555?style=flat-square" alt="AGPL-3.0" /></a>
  </p>
</div>

## 背景与原理

在 macOS 上使用蓝牙耳机播放音频时，若会议软件或其他应用程序请求麦克风输入，系统会自动将蓝牙耳机从 A2DP 模式切换至 HFP/HSP 模式，导致音频输出质量明显下降。该行为由蓝牙协议规范及系统机制决定，无法在系统设置中直接禁用。

| 协议模式 | 音频规格 | 典型用途 | 麦克风输入 |
| :--- | :--- | :--- | :--- |
| A2DP (Advanced Audio Distribution Profile) | 立体声，44.1 kHz / 16-bit 及以上 | 高质量音频播放 | 不支持 |
| HFP / HSP (Hands-Free / Headset Profile) | 单声道，8 kHz | 双向语音通话 | 支持 |

MicLockd 基于 `CoreAudio` 监听系统默认音频输入设备变更。通过将默认输入设备固定为 Mac 内置麦克风或其他非蓝牙设备，或拦截蓝牙输入设备切换，可使蓝牙耳机保持在 A2DP 模式下工作。

## 功能

- **默认输入设备锁定**：监听默认音频输入设备变更，在被系统或第三方应用修改时自动恢复为已锁定设备。
- **防蓝牙抢麦**：无需锁定单一设备即可启用；当默认输入切换为蓝牙设备时自动拦截，并按优先级回退至内置、USB 或其他非蓝牙输入设备。
- **断连检测与备用设备**：支持配置备用输入设备；主设备断开后自动切换至备用设备，主设备重新连接后自动恢复。
- **休眠唤醒恢复**：系统休眠唤醒后重新校验并恢复默认输入设备状态。
- **设备传输类型识别**：区分显示内置、USB、蓝牙、连续互通、隔空播放、虚拟及外接音频输入设备。
- **菜单栏常驻**：通过菜单栏图标查看运行状态并切换设备，支持系统通知提醒与开机自启动。

## 预览

<div align="center">
  <img src="images/app.png" width="520" alt="MicLockd 主界面" />
</div>

## 安装

### 系统要求

- macOS 13.0 及以上

### 下载安装

1. 从 [Releases](https://github.com/MisakaTAT/MicLockd/releases) 下载 `MicLockd.dmg`，双击打开后将 `MicLockd.app` 拖入 `Applications` 目录。
2. 应用使用 Ad-hoc 签名，首次运行如遇系统隔离拦截，可在终端执行以下命令移除隔离属性：

```bash
sudo xattr -d com.apple.quarantine /Applications/MicLockd.app
```

## 使用

- **固定单一输入设备**：在主窗口或菜单栏中选择目标麦克风并点击「锁定」；如有热插拔需求，可同时设置备用设备。
- **仅阻止蓝牙输入切换**：保持未锁定状态，开启「防蓝牙抢麦」即可在多个非蓝牙输入设备间自由切换。

## 从源码构建

需要已安装 Xcode（macOS 13.0+ SDK）：

```bash
xcodebuild -project MicLockd.xcodeproj \
  -scheme MicLockd \
  -configuration Release \
  -sdk macosx \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  DEVELOPMENT_TEAM=""
```

构建产物输出至 `build/DerivedData/Build/Products/Release/MicLockd.app`。

## 许可证

本项目采用 [GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE) 协议发布。
