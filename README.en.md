<div align="center">
  <img src="docs/assets/logo-rounded.svg" width="112" height="112" alt="iap2loc logo" />
  <h1>iap2loc</h1>
  <p><strong>Change location directly on your iPhone or iPad, or control an iOS device from a cross-platform client.</strong></p>
  <p>Single-point location · Route simulation · Map selection · GPX import</p>
  <p>
    <a href="https://github.com/D1ngtalk/iap2loc/releases">Download</a> ·
    <a href="README-iOS.md">iOS guide</a> ·
    <a href="README-Android.md">Android guide</a>
  </p>
  <p><a href="README.md">中文</a> · <strong>English</strong> · <a href="README.ja.md">日本語</a></p>
</div>

## Two ways to control location

**iap2loc is a virtual location tool for on-device iOS use and cross-platform connections.** Keep a location fixed at chosen coordinates or simulate movement along a route for location app development, route playback, and testing on your own devices.

The native iOS app runs directly on the iPhone or iPad whose location you want to change. It offers Apple Maps, freehand routes, road routing, and checks whether the system has adopted the location, **without a computer or Bluetooth pairing**.<br>
Cross-platform clients run on Windows, macOS, or Android and control another iPhone or iPad over Bluetooth. They provide a Web console, device session management, and route playback; desktop clients also support command-line automation. Both approaches support single-point locations, GPX routes, and location parameters. See the feature comparison below for differences.

## Downloads and system requirements

Visit [GitHub Releases](https://github.com/D1ngtalk/iap2loc/releases). **Choose the bundled build for your platform first** to get started with its built-in identity. Standard builds are also available for users who want to use their own identity.

| Platform | Bundled build (recommended) | Standard build | Requirements |
| --- | --- | --- | --- |
| **iOS 16+** | `iap2loc-ios-bundled.ipa` | `iap2loc-ios.ipa` | Install on the iPhone or iPad whose location you want to change; unsigned IPA, requires re-signing |
| Windows 10/11 x64 | `iap2loc-windows-x64-bundled.exe` | `iap2loc-windows-x64.exe` | Bluetooth support and pairing with the target iPhone or iPad |
| macOS Apple Silicon | `iap2loc-macos-arm64-bundled.dmg` | `iap2loc-macos-arm64.dmg` | Bluetooth permission and a connection to the target iPhone or iPad |
| macOS Intel | `iap2loc-macos-x64-bundled.dmg` | `iap2loc-macos-x64.dmg` | Bluetooth permission and a connection to the target iPhone or iPad |
| Android 8.0+ | `iap2loc-android-bundled.apk` | `iap2loc-android.apk` | Bluetooth support; follow onboarding for permissions and pairing |

The repository contains no MFi private keys or certificates. Bundled installers use a built-in identity. The iOS bundled build still supports importing your own identity, and a complete imported identity takes priority. Available downloads depend on the assets attached to each release.

Desktop releases include their runtime, so no separate .NET installation is needed. macOS packages are ad-hoc signed and are not notarized with an Apple Developer ID. If you trust the source, allow the app to open in the system's Privacy & Security settings.

> [!IMPORTANT]
> **The minimum iOS app version and target device compatibility are different requirements.** The native app requires iOS 16+; external clients can connect to older iOS devices. The project has test records for iPhone 6 (iOS 12.5.8), iPhone 11 (iOS 26.6), and iPhone 17 (iOS 27.0). Actual compatibility depends on the device, system version, and connection state.
>
> iOS 26 and later may require [refreshing the location cache](#location-is-running-but-the-system-position-has-not-changed). Enabling Wi-Fi or cellular data may also affect whether route simulation is adopted.

## Quick start

### Change location directly on an iPhone or iPad

1. **Install the app:** Prefer `iap2loc-ios-bundled.ipa`, re-sign it, and install it on your iPhone or iPad.
2. **Complete onboarding:** Read the disclaimer and allow location access. The bundled build uses its built-in identity by default; you can also import your own.
3. **Choose a target:** Tap the map or search for a place. To simulate movement, switch to Route mode and draw or import a route.
4. **Start location:** Adjust the parameters, tap Start Location, and watch the location status and system blue dot. A connection or successful authentication alone does not mean the system has adopted the location.
5. **End the simulation:** Tap Stop Location. In Route mode, you can also pause movement while keeping the location session active.

### Connect to an iPhone or iPad from Windows, macOS, or Android

1. **Install the client:** Prefer the bundled installer for your platform. Run the EXE on Windows; drag the app from the DMG into Applications on macOS; install the APK and grant the requested permissions on Android.
2. **Prepare the connection:** The bundled build uses its built-in identity. Pair the iPhone or iPad in the system Bluetooth settings. On macOS, you can try connecting directly to a device using the same Apple ID.
3. **Open the console:** After starting a desktop client, visit <http://127.0.0.1:8737/>. On Android, use the console inside the app.
4. **Add the device:** Select the target iPhone or iPad and confirm that connection and authentication complete.
5. **Apply the location:** Select a point on the map or switch to Route mode and import a GPX file. Adjust the parameters, click Apply Changes, and check the actual location on the iPhone or iPad.

Other devices on the same LAN can access the console at `http://<client device IP>:8737/`, provided the port is reachable.

### Location is running but the system position has not changed

iOS combines location sources including satellites, Wi-Fi, cellular networks, and accessories. To switch sources, try refreshing the cache on the target iPhone or iPad:

1. Turn off Wi-Fi, cellular data, and Location Services, then wait about ten seconds.
2. Turn only Location Services back on, keeping the iap2loc location session running.
3. Open Apple's Maps app and check whether the blue dot is close to the target.
4. Once stable, enable Wi-Fi first, then try restoring cellular data while continuing to watch the position.

If repeated attempts fail or Maps only shows a large location circle, turn those services off, restart the device, reconnect, set the target, and check again. For native iOS mode, restart the app; external clients need to reconnect over Bluetooth.

## Feature comparison

Cross-platform clients include Windows, macOS, and Android. Platform-specific support is shown separately.

| Feature | iOS | Windows | macOS | Android |
| --- | :---: | :---: | :---: | :---: |
| Client type | Native on-device app | Desktop client + Web console | Desktop client + Web console | Android app + Web console |
| Change location on the same iPhone or iPad | ✅ | ❌ | ❌ | ❌ |
| Control another iPhone or iPad over Bluetooth | ❌ | ✅ | ✅ | ✅ |
| Web console / LAN access | ❌ | ✅ | ✅ | ✅ |
| Multiple-device connection management | ❌ | ✅ | ✅ | ✅ |
| Map selection / place search / coordinate input | ✅ | ✅ | ✅ | ✅ |
| Save favorite locations | ✅ | ✅ | ✅ | ✅ |
| Save and restore entire routes | ✅ | ❌ | ❌ | ❌ |
| Altitude / accuracy / random offset settings | ✅ | ✅ | ✅ | ✅ |
| Build routes by tapping the map / import GPX | ✅ | ✅ | ✅ | ✅ |
| Freehand routes | ✅ | ❌ | ❌ | ❌ |
| Road routing with Apple Maps | ✅ | ❌ | ❌ | ❌ |
| Constant-speed / GPX timestamp playback | ✅ | ✅ | ✅ | ✅ |
| Speed jitter / realistic turn slowdown | ✅ | ❌ | ❌ | ❌ |
| Route looping / stop at the endpoint | ✅ | ✅ | ✅ | ✅ |
| Seek progress / pause movement independently | ✅ | ❌ | ❌ | ❌ |
| Check system location source / adoption status | ✅ | ❌ | ❌ | ❌ |
| Compatible JSON configuration and favorites | ✅ | ✅ | ✅ | ✅ |
| In-app onboarding | ✅ | ❌ | ❌ | ✅ |
| Command line / scripting | ❌ | ✅ | ✅ | ❌ |

For details, see the [iOS guide](README-iOS.md), [Android guide](README-Android.md), and [macOS platform notes](README-macOS.md).

## Command line

Desktop clients provide a command-line interface for scripting and protocol diagnostics.

<details>
<summary>Show command examples and options</summary>

Run from the directory containing the Windows executable or the macOS app's `Contents/MacOS` directory, using the actual executable name:

```bash
./iap2loc devices
./iap2loc serve --port 8737
./iap2loc run --transport bt --mac AA:BB:CC:DD:EE:FF --lat 31.2304 --lon 121.4737
./iap2loc run --transport bt --mac AA:BB:CC:DD:EE:FF --probe -v
./iap2loc run --transport tcp --host 127.0.0.1 --port 12345 --lat 31.2304 --lon 121.4737
./iap2loc inspect-identity --identity ./identity
```

| Option | Purpose |
| --- | --- |
| `--lat`, `--lon` | Target latitude and longitude |
| `--alt`, `--speed`, `--bearing`, `--accuracy` | Additional NMEA fields |
| `--quality`, `--satellites` | GGA quality and satellite count; defaults: 1 / 8 |
| `--rate` | Default interval in milliseconds; the device's subscription takes priority |
| `--identity` | MFi identity directory |
| `--config` | Configuration path; defaults to `iap2loc.json` in the program directory |
| `--fixed-identity`, `--fixed-adapter` | Disable the corresponding identity or address randomization |
| `--probe`, `-v` | Identification probe only; verbose protocol logs |

`--sentences` has been removed. Only GGA/RMC are sent.

</details>

## MFi identity and security

The repository contains no MFi private keys or certificates. MFi authentication requires a legitimately obtained accessory identity. Bundled builds use a built-in identity; the file layout for a self-managed identity is:

```text
identity/
├── identity.pk8       # PKCS#8 DER P-256 private key
└── certificate.p7b    # Accessory certificate chain
```

Import files inside the iOS or Android app, or specify a directory with `--identity ./identity` on desktop.

Configuration and favorites are saved in `iap2loc.json`; MFi identity files are managed separately. Accessory names, serial numbers, and address settings are used for accessory identification and do not change the physical Bluetooth hardware address. **Do not commit keys, certificates, secrets in configuration files, or real device logs to GitHub.**

## Building from source and CI

```bash
dotnet build Iap2Loc.csproj -c Release
# Windows self-contained single file
dotnet publish Iap2Loc.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:EnableCompressionInSingleFile=true -o dist
# macOS: run the repository script on a Mac with the matching architecture
bash scripts/package-macos.sh arm64 dist/iap2loc-macos-arm64.dmg
# Use x64 for an Intel Mac
# Android: requires JDK 17+ and the Android SDK; see README-Android.md
cd android && ./gradlew :core:test :app:assembleRelease
# iOS: requires macOS and Xcode 15+; see README-iOS.md
brew install xcodegen && ./scripts/generate-ios-project.sh
```

macOS packaging also requires Xcode Command Line Tools (`clang`, `xcrun`). Each platform is built with GitHub Actions:

- [macOS workflow](.github/workflows/macos.yml): builds ARM64 and Intel packages, mounts the DMGs, and runs smoke tests.
- [Android workflow](.github/workflows/android.yml): runs unit and interoperability tests, builds the APK, and runs emulator smoke tests.
- [iOS workflow](.github/workflows/ios.yml): generates the Xcode project and packages an unsigned IPA. By default, it runs only core and launch smoke tests. Full unit tests, C# golden-vector comparisons, and UI regression tests run only when `debug` is explicitly enabled.

Normal branch pushes and PRs produce Actions artifacts, not releases. Passing simulator and CI checks does not mean a real iPhone or iPad has adopted accessory location; verify the result on the device.

### Automatic releases from tags

After pushing the code, create and push a version tag on a commit containing the updated workflows, for example:

```bash
git tag v0.3.0
git push origin v0.3.0
```

This version number is only an example; use a new, unpublished version when releasing. The [unified release workflow](.github/workflows/release.yml) builds Windows, both macOS architectures, Android, and iOS in parallel. It creates a draft release only after all configured checks pass and the Android build is confirmed to use production signing. Once all five installers have been uploaded and verified, the draft is published automatically with GitHub-generated release notes. iOS uses smoke tests by default; full unit and UI tests require explicitly enabling `debug`. Releases for the same tag run serially and are not canceled by ordinary branch CI.

Tags follow SemVer with a `v` prefix: for example, `v0.3.0` is a stable release, while `v0.3.0-rc.1`, `v0.3.0-beta.1`, and `v0.2.1-android` are prereleases. Build metadata such as `+build.1` is supported. Invalid formats fail before platform builds begin.

| Platform | Installer |
| --- | --- |
| Windows | `iap2loc-windows-x64.exe` |
| macOS | `iap2loc-macos-arm64.dmg`, `iap2loc-macos-x64.dmg` |
| Android | `iap2loc-android.apk` |
| iOS | `iap2loc-ios.ipa` (unsigned; requires re-signing) |

Releases provide these files directly, without extra IPA compression or separate SHA256 files. Integrity is still checked before building and uploading; internal checksum manifests are kept in Actions artifacts.

Android publishing requires the [four APK signing secrets](README-Android.md#签名与-ci). The repository contains no MFi private keys or certificates. Publishing uses the repository's `GITHUB_TOKEN`, with no additional PAT required. Configuration checks and simulated release tests run in relevant PRs without real identities or actual release creation.

If the environment, signing configuration, or upload fails temporarily, rerun the failed jobs in Actions, or enter an existing tag under **Release all platforms → Run workflow** to rebuild. Interrupted uploads leave a draft; a rerun fills in missing assets and then publishes it. Already published releases with complete assets are skipped. Published releases with missing assets stop for manual handling. Create a new tag for code fixes rather than moving a published tag. If artifacts have expired, rerun all builds.

Manual release publishing and single-platform workflow reruns remain available for attaching platform assets to an existing release. Automatic tag releases call the builds directly and do not trigger a duplicate build round afterward.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| No devices on macOS | System Bluetooth permission, pairing, and IOBluetooth enumeration |
| Device found but connection fails | Whether SDP advertises the iAP2 UUID and the RFCOMM channel is available |
| Identification rejected | Inspect identification messages with `--probe -v` |
| Authentication fails | Legitimate MFi identity files and the certificate chain |
| Native iOS mode fails to start | Virtual accessory endpoint diagnostics in Settings; identity completeness and key/certificate match |
| Running or authenticated, but location does not change | System location source and distance to target; try [refreshing the cache](#location-is-running-but-the-system-position-has-not-changed) |
| Console inaccessible over LAN | Firewall access to port 8737 and whether both devices are on the same subnet |
| Actions succeeded but no DMG in Releases | Ordinary branch builds only produce artifacts; tag releases require all platforms to pass. Check the Release all platforms publishing job and draft state |

### The accuracy circle grows to kilometres, or the dot stops following

iOS fuses the accessory fix with its own Wi-Fi/cellular location. Once the fused result is pulled towards the network fix, the accuracy circle becomes kilometres wide and the dot stops following the injected coordinate. Rebuilding the location session once clears it:

1. Turn **Wi-Fi** off.
2. Turn **Location Services** off (Settings → Privacy & Security → Location Services).
3. Turn **Location Services** back on.
4. Wait a few seconds until the position follows the injected coordinate again.
5. Turn **Wi-Fi** back on.

Wi-Fi can normally stay on afterwards. The tool also reduces the triggers: the path clock freezes while no app is subscribed, a target jump beyond 500 m starts a 2.5 s cold stream instead of an impossible displacement, and a dropped link is reconnected automatically.

### The locked screen falls back to the real location

An accessory fix only exists while an app subscribes; iOS controls that subscription with `0xFFFA` / `0xFFFC`. When the screen locks and nothing keeps requesting location, iOS falls back to its own Wi-Fi/cellular fix, so the injected coordinate is lost and unlocking shows "the dot jumps a long way and the circle grows".

To keep the injected position while the screen is locked, something has to keep consuming location in the background:

- start a turn-by-turn navigation session (Apple Maps or a third-party navigation app) and lock the phone;
- or use a GPS logging app with "Always" location permission.

As long as the subscription survives, `0xFFFC` never arrives, the position stays at the injected point while locked, and unlocking does not jump. The cost is battery.

## License and acknowledgements

By using this software, you acknowledge that you have read and accepted the [disclaimer](ios/iap2loc/Resources/disclaimer.md).

This project is licensed under [GPL-3.0](LICENSE). Binary distribution must comply with the license and its source availability obligations.

The implementation draws on [DiPlay](https://github.com/shihabal3amri/DiPlay) and [WinPlay](https://github.com/Roylyl/WinPlay). Thanks to these projects and the community for sharing their work.

[Linux Do community](https://linux.do/)
