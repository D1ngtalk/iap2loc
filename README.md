<div align="center">
  <img src="docs/assets/logo-rounded.svg" width="112" height="112" alt="iap2loc logo" />
  <h1>iap2loc</h1>
  <p><strong>在 iPhone 或 iPad 上修改本机定位，或通过跨平台客户端控制 iOS 设备。</strong></p>
  <p>单点定位 · 路径模拟 · 地图选点 · GPX 导入</p>
  <p>
    <a href="https://github.com/D1ngtalk/iap2loc/releases">下载应用</a> ·
    <a href="README-iOS.md">iOS 使用指南</a> ·
    <a href="README-Android.md">Android 使用指南</a>
  </p>
  <p><strong>中文</strong> · <a href="README.en.md">English</a> · <a href="README.ja.md">日本語</a></p>
</div>

## 两种方式，掌控定位

**iap2loc 是一款支持 iOS 本机修改与跨平台连接的虚拟定位工具。** 可以让位置停留在指定坐标，也可以沿路线模拟移动，用于定位应用开发、路线回放与自有设备测试。

iOS 本机版在需要修改定位的 iPhone 或 iPad 上直接运行，提供原生 Apple 地图、手绘路径、路网规划与系统定位生效检查，**无需电脑或蓝牙配对**。<br>
跨平台客户端运行在 Windows、macOS 或 Android 上，通过蓝牙控制另一台 iPhone 或 iPad，提供 Web 控制台、设备会话管理与路径回放，桌面版还支持命令行自动化。两者均支持单点定位、GPX 路径和定位参数调整，具体差异见下方功能对照表。

## 下载与系统要求

前往 [GitHub Releases](https://github.com/D1ngtalk/iap2loc/releases)，**优先下载对应平台的 bundled 版本**，使用内置身份即可开始配置。需要使用自己身份的用户也可选择普通版本。

| 平台 | bundled 版本（推荐） | 普通版本 | 使用要求 |
| --- | --- | --- | --- |
| **iOS 16+** | `iap2loc-ios-bundled.ipa` | `iap2loc-ios.ipa` | 安装到需要修改定位的 iPhone 或 iPad；IPA 未签名，需重签名安装 |
| Windows 10/11 x64 | `iap2loc-windows-x64-bundled.exe` | `iap2loc-windows-x64.exe` | 支持蓝牙，并与目标 iPhone 或 iPad 配对 |
| macOS Apple Silicon | `iap2loc-macos-arm64-bundled.dmg` | `iap2loc-macos-arm64.dmg` | 允许蓝牙访问，连接目标 iPhone 或 iPad |
| macOS Intel | `iap2loc-macos-x64-bundled.dmg` | `iap2loc-macos-x64.dmg` | 允许蓝牙访问，连接目标 iPhone 或 iPad |
| Android 8.0+ | `iap2loc-android-bundled.apk` | `iap2loc-android.apk` | 支持蓝牙，按引导完成权限与配对 |

仓库不包含任何 MFi 私钥和证书。bundled 安装包使用内置身份；iOS bundled 版仍可导入自己的身份，完整导入的身份优先使用。各平台以对应 Release 实际提供的附件为准。

桌面发布版自带运行时，无需另装 .NET。macOS 安装包采用 ad-hoc 签名，未进行 Apple Developer ID 公证，可在信任来源后通过系统「隐私与安全性」批准打开。

> [!IMPORTANT]
> **iOS App 的最低安装版本与目标设备兼容性是两回事。** 本机 App 要求 iOS 16+；外部客户端可连接更早的 iOS 设备。项目已有 iPhone 6（iOS 12.5.8）、iPhone 11（iOS 26.6）、iPhone 17（iOS 27.0）的测试记录，具体可用性仍取决于设备、系统版本和连接状态。
>
> iOS 26 及更高版本可能需要[刷新定位缓存](#定位已启动但系统位置没有变化)，开启 Wi-Fi 或蜂窝数据后也可能影响路径模拟的采纳。

## 快速开始

### 在 iPhone 或 iPad 上修改本机定位

1. **安装 App**：优先下载 `iap2loc-ios-bundled.ipa`，重签名后安装到 iPhone 或 iPad。
2. **完成引导**：阅读免责声明并允许定位访问。bundled 版默认使用内置身份，也可按需导入自己的身份。
3. **选择目标**：轻点地图或搜索地点；需要模拟移动时切换「路径」，绘制或导入路线。
4. **启动定位**：调整参数后点击「启动定位」，观察定位状态及系统蓝点。已连接或已认证并不代表系统已经采纳定位。
5. **结束模拟**：点击「停止定位」。路径模式下也可仅暂停移动，保留定位会话。

### 从 Windows、macOS 或 Android 连接 iPhone 或 iPad

1. **安装客户端**：优先选择对应平台的 bundled 安装包；Windows 运行 EXE；macOS 将 DMG 中的 App 拖入 Applications；Android 安装 APK 并按引导授予权限。
2. **准备连接**：bundled 版使用内置身份，通过系统蓝牙设置配对 iPhone 或 iPad。macOS 可尝试直接连接同 Apple ID 下的设备。
3. **打开控制台**：桌面版启动后访问 <http://127.0.0.1:8737/>；Android 直接使用 App 内的控制台。
4. **添加设备**：选择目标 iPhone 或 iPad，确认连接完成并通过认证。
5. **应用位置**：地图选点或切换「路径」导入 GPX，调整参数后点击「应用修改」，再检查 iPhone 或 iPad 的实际定位。

同一局域网的其他设备可通过 `http://<运行客户端的设备 IP>:8737/` 访问控制台，需确保端口可达。

### 定位已启动但系统位置没有变化

iOS 会融合卫星、Wi-Fi、蜂窝网络与配件等定位来源。需要切换定位源时，可在目标 iPhone 或 iPad 上按以下步骤刷新缓存：

1. 关闭 Wi-Fi、蜂窝数据和定位服务，等待约十秒。
2. 仅重新打开定位服务，保持 iap2loc 的定位会话运行。
3. 打开系统「地图」，检查蓝点是否接近目标位置。
4. 确认稳定后先打开 Wi-Fi，再尝试恢复蜂窝数据，并继续观察位置。

若反复操作仍无效，或地图仅显示大范围定位圈，可关闭上述服务后重启设备，再重新连接、设置目标并检查。iOS 本机模式重新启动 App 即可，外部客户端模式需重新连接蓝牙。

## 功能对照

跨平台客户端包括 Windows、macOS 和 Android；平台限定功能在表中注明。

| 功能 | iOS | Windows | macOS | Android |
| --- | :---: | :---: | :---: | :---: |
| 客户端类型 | 原生本机 App | 桌面客户端 + Web 控制台 | 桌面客户端 + Web 控制台 | Android App + Web 控制台 |
| 直接修改当前 iPhone 或 iPad 的定位 | ✅ | ❌ | ❌ | ❌ |
| 通过蓝牙控制另一台 iPhone 或 iPad | ❌ | ✅ | ✅ | ✅ |
| Web 控制台 / 局域网访问 | ❌ | ✅ | ✅ | ✅ |
| 多设备连接管理 | ❌ | ✅ | ✅ | ✅ |
| 地图选点 / 地点搜索 / 坐标输入 | ✅ | ✅ | ✅ | ✅ |
| 单点位置收藏 | ✅ | ✅ | ✅ | ✅ |
| 整条路径收藏与恢复 | ✅ | ❌ | ❌ | ❌ |
| 海拔 / 精度 / 随机偏移设置 | ✅ | ✅ | ✅ | ✅ |
| 地图连点路径 / GPX 导入 | ✅ | ✅ | ✅ | ✅ |
| 手绘路径 | ✅ | ❌ | ❌ | ❌ |
| Apple 地图路网规划 | ✅ | ❌ | ❌ | ❌ |
| 匀速 / GPX 时间戳回放 | ✅ | ✅ | ✅ | ✅ |
| 速度抖动 / 拟真转弯减速 | ✅ | ❌ | ❌ | ❌ |
| 路径循环 / 到终点停止 | ✅ | ✅ | ✅ | ✅ |
| 拖动进度 / 独立暂停移动 | ✅ | ❌ | ❌ | ❌ |
| 系统定位来源 / 生效状态检查 | ✅ | ❌ | ❌ | ❌ |
| 兼容的 JSON 配置与收藏 | ✅ | ✅ | ✅ | ✅ |
| App 内新手引导 | ✅ | ❌ | ❌ | ✅ |
| 命令行 / 脚本控制 | ❌ | ✅ | ✅ | ❌ |

详细用法见 [iOS 使用指南](README-iOS.md)、[Android 使用指南](README-Android.md) 与 [macOS 平台说明](README-macOS.md)。

## 命令行

桌面客户端提供命令行入口，可用于脚本控制与协议诊断。

<details>
<summary>展开命令示例与参数说明</summary>

在 Windows 的可执行文件所在目录，或 macOS App 的 `Contents/MacOS` 目录运行（按实际文件名调用）：

```bash
./iap2loc devices
./iap2loc serve --port 8737
./iap2loc run --transport bt --mac AA:BB:CC:DD:EE:FF --lat 31.2304 --lon 121.4737
./iap2loc run --transport bt --mac AA:BB:CC:DD:EE:FF --probe -v
./iap2loc run --transport tcp --host 127.0.0.1 --port 12345 --lat 31.2304 --lon 121.4737
./iap2loc inspect-identity --identity ./identity
```

| 参数 | 用途 |
| --- | --- |
| `--lat`, `--lon` | 目标纬度、经度 |
| `--alt`, `--speed`, `--bearing`, `--accuracy` | NMEA 附加字段 |
| `--quality`, `--satellites` | GGA 质量与卫星数，默认 1 / 8 |
| `--rate` | 默认周期（毫秒），设备订阅值优先 |
| `--identity` | MFi 身份目录 |
| `--config` | 配置文件路径（默认程序目录的 `iap2loc.json`） |
| `--fixed-identity`, `--fixed-adapter` | 禁用对应的身份或地址随机行为 |
| `--probe`, `-v` | 仅探测识别、详细协议日志 |

`--sentences` 已移除，当前仅发送 GGA/RMC。

</details>

## MFi 身份与安全

仓库不包含任何 MFi 私钥和证书。完成 MFi 认证需要合法取得的配件身份；bundled 构建使用内置身份，自行管理的身份文件结构如下：

```text
identity/
├── identity.pk8       # PKCS#8 DER P-256 私钥
└── certificate.p7b    # 配件证书链
```

iOS 与 Android 可在 App 内导入；桌面客户端可通过 `--identity ./identity` 指定路径。

配置与收藏使用 `iap2loc.json` 保存，MFi 身份文件单独管理。配件名称、序列号与地址相关配置用于配件识别，不等于修改真实蓝牙硬件地址。**不要将密钥、证书、配置中的秘密或真实设备日志提交到 GitHub。**

## 源码构建与 CI

```bash
dotnet build Iap2Loc.csproj -c Release
# Windows 自包含单文件
dotnet publish Iap2Loc.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:EnableCompressionInSingleFile=true -o dist
# macOS：在对应架构的 Mac 上使用仓库脚本
bash scripts/package-macos.sh arm64 dist/iap2loc-macos-arm64.dmg
# Intel Mac 改为 x64
# Android：需要 JDK 17+ 与 Android SDK，详见 README-Android.md
cd android && ./gradlew :core:test :app:assembleRelease
# iOS：需要 macOS 与 Xcode 15+，详见 README-iOS.md
brew install xcodegen && ./scripts/generate-ios-project.sh
```

macOS 打包还需要 Xcode Command Line Tools（`clang`、`xcrun`）。各平台由 GitHub Actions 构建：

- [macOS 工作流](.github/workflows/macos.yml)：分别构建 ARM64 与 Intel 安装包，挂载并冒烟测试 DMG。
- [Android 工作流](.github/workflows/android.yml)：运行单元与互通测试，构建 APK，并在模拟器上冒烟测试。
- [iOS 工作流](.github/workflows/ios.yml)：生成 Xcode 工程、打包未签名 IPA，默认仅运行核心与启动冒烟测试；显式开启 `debug` 后才执行完整单元测试、C# 黄金向量比对与 UI 回归。

普通分支 push/PR 生成 Actions Artifact，不创建 Release。模拟器和 CI 的通过不代表真实 iPhone 或 iPad 已采纳配件定位，实际效果需在设备上检查。

### 推标签自动发布

将代码推送后，对包含新版工作流的提交创建并推送版本标签，例如：

```bash
git tag v0.3.0
git push origin v0.3.0
```

上面的版本号仅为示例，发布时使用尚未发布的新版本号。[统一发布工作流](.github/workflows/release.yml) 会并行调用 Windows、macOS 两种架构、Android 和 iOS 构建；所有配置的验证通过，并确认 Android 使用正式签名后，才创建草稿 Release。上传并确认五个安装包齐全后，草稿自动转为公开版本，更新说明由 GitHub 自动生成。iOS 默认仅做冒烟验证，显式开启 `debug` 才运行完整单元与 UI 测试。同一标签的发布会串行执行，不被普通分支 CI 取消。

标签遵循带 `v` 前缀的 SemVer，例如 `v0.3.0` 为正式版，`v0.3.0-rc.1`、`v0.3.0-beta.1`、`v0.2.1-android` 为预发布；也支持 `+build.1` 构建元数据。格式错误会在平台构建前失败。

| 平台 | 安装包 |
| --- | --- |
| Windows | `iap2loc-windows-x64.exe` |
| macOS | `iap2loc-macos-arm64.dmg`、`iap2loc-macos-x64.dmg` |
| Android | `iap2loc-android.apk` |
| iOS | `iap2loc-ios.ipa`（未签名，需要重签名安装） |

Release 直接提供上述文件，不额外压缩 IPA 或附带独立 SHA256 文件。构建与上传前仍校验文件完整性，内部校验清单保留在 Actions artifact。

Android 发布需配置[四项 APK 签名 Secrets](README-Android.md#签名与-ci)。仓库不包含任何 MFi 私钥和证书。发布使用仓库自带的 `GITHUB_TOKEN`，无需额外 PAT。配置自检和模拟发布测试在相关 PR 中运行，不使用真实身份或创建真实 Release。

如果环境、签名配置或上传临时失败，可在 Actions 中重跑失败的作业，也可在 **Release all platforms → Run workflow** 中填写已有标签重新构建。上传中断会保留草稿，重跑时补齐附件后发布；已公开且附件齐全时跳过重复发布，已公开但附件缺失时停止并要求人工处理。代码修复应创建新标签，不要移动已发布标签；Artifact 已过期时需重跑全部构建。

现有手动发布 Release 和单平台工作流的手动重跑入口仍保留，用于向已有 Release 上传对应平台附件。自动标签发布由统一工作流直接调用构建，完成后不会再触发一轮重复构建。

## 故障排查

| 现象 | 检查方向 |
| --- | --- |
| macOS 没有设备 | 系统蓝牙权限、是否配对、IOBluetooth 枚举 |
| 找到设备但连不上 | SDP 是否公布 iAP2 UUID、RFCOMM channel 是否可用 |
| Identification 被拒绝 | 使用 `--probe -v` 检查识别消息 |
| Authentication 失败 | 检查合法 MFi 身份文件与证书链 |
| iOS 本机模式无法启动 | 在设置中查看虚拟配件端点诊断，确认身份完整且匹配 |
| 已启动或已认证，但定位不变 | 检查系统定位来源与目标距离，尝试[刷新定位缓存](#定位已启动但系统位置没有变化) |
| 局域网打不开控制台 | 防火墙是否放行 8737 端口、两台设备是否在同一网段 |
| Actions 成功但 Releases 无 DMG | 普通分支构建只生成 Artifact；标签发布需全部平台通过，查看 Release all platforms 的发布作业和草稿状态 |

### 定位出现公里级大圆，或点不再跟随

iOS 会把配件定位与它自己的 Wi-Fi/蜂窝定位做融合。一旦融合结果被网络定位拉偏，精度圈会变成公里级，点也不再跟随注入坐标；此时重建一次定位会话即可：

1. 关闭 **Wi-Fi**；
2. 关闭 **定位服务**（设置 → 隐私与安全性 → 定位服务）；
3. 重新打开 **定位服务**；
4. 等待几秒，确认定位已经跟随注入坐标；
5. 再打开 **Wi-Fi**。

之后通常可以一直保持 Wi-Fi 开启。工具侧也会尽量减少触发：没有 App 订阅时冻结路径进度、目标跳变超过 500 m 时先静默 2.5 s 再以新位置作为首帧重发、链路中断后自动重连。

### 锁屏后位置回到真实位置

配件定位只在有 App 订阅时生效，iOS 用 `0xFFFA` / `0xFFFC` 控制这个订阅。锁屏后如果没有 App 继续取定位，iOS 就回到自己的 Wi-Fi/蜂窝定位，注入坐标随之失效，解锁时表现为"点跳一大段 + 精度圈变大"。

要让锁屏期间也保持在注入点，需要一个**在后台持续取定位**的 App：

- 开一次 turn-by-turn 导航（Apple 地图或第三方导航）后锁屏放着；
- 或使用带"始终"定位权限的 GPS 记录类 App。

只要订阅不断，`0xFFFC` 就不会到来，位置在锁屏期间也停在注入点，解锁时不会跳。代价是耗电。

## 许可与致谢

使用本软件表示您已阅读并接受[免责声明](ios/iap2loc/Resources/disclaimer.md)。

本项目遵循 [GPL-3.0](LICENSE)。分发二进制时须遵守许可证与源码提供义务。

实现思路参考 [DiPlay](https://github.com/shihabal3amri/DiPlay) 和 [WinPlay](https://github.com/Roylyl/WinPlay)，感谢相关项目与社区的分享。

[Linux Do 社区](https://linux.do/)
