<div align="center">
  <img src="docs/assets/logo-rounded.svg" width="112" height="112" alt="iap2loc ロゴ" />
  <h1>iap2loc</h1>
  <p><strong>iPhone・iPad 本体で位置情報を変更。クロスプラットフォームクライアントから iOS デバイスを操作することもできます。</strong></p>
  <p>単一地点の指定 · ルートシミュレーション · 地図での地点選択 · GPX インポート</p>
  <p>
    <a href="https://github.com/D1ngtalk/iap2loc/releases">ダウンロード</a> ·
    <a href="README-iOS.md">iOS ガイド</a> ·
    <a href="README-Android.md">Android ガイド</a>
  </p>
  <p><a href="README.md">中文</a> · <a href="README.en.md">English</a> · <strong>日本語</strong></p>
</div>

## 位置情報を操作する 2 つの方法

**iap2loc は、iOS デバイス本体での操作とクロスプラットフォーム接続に対応した仮想位置情報ツールです。** 指定した座標に位置を固定したり、ルートに沿って移動をシミュレートしたりできます。位置情報アプリの開発、ルートの再生、所有するデバイスでのテストに利用できます。

iOS ネイティブ版は、位置情報を変更したい iPhone・iPad 本体で動作します。Apple マップ、手描きルート、道路に沿った経路検索、システムによる位置情報の採用状況の確認に対応し、**パソコンや Bluetooth ペアリングは不要です**。<br>
クロスプラットフォームクライアントは Windows・macOS・Android で動作し、Bluetooth 経由で別の iPhone・iPad を操作します。Web コンソール、デバイスのセッション管理、ルート再生を備え、デスクトップ版ではコマンドラインによる自動化も可能です。どちらも単一地点の指定、GPX ルート、位置情報パラメーターの調整に対応しています。違いは下の機能比較表をご覧ください。

## ダウンロードとシステム要件

[GitHub Releases](https://github.com/D1ngtalk/iap2loc/releases) から、**お使いのプラットフォームの bundled 版を優先してダウンロードしてください**。内蔵の認証用アイデンティティで設定を始められます。ご自身のアイデンティティを使う場合は通常版も選択できます。

| プラットフォーム | bundled 版（推奨） | 通常版 | 利用要件 |
| --- | --- | --- | --- |
| **iOS 16+** | `iap2loc-ios-bundled.ipa` | `iap2loc-ios.ipa` | 位置情報を変更する iPhone・iPad にインストール。IPA は未署名のため再署名が必要 |
| Windows 10/11 x64 | `iap2loc-windows-x64-bundled.exe` | `iap2loc-windows-x64.exe` | Bluetooth 対応、対象の iPhone・iPad とのペアリング |
| macOS Apple Silicon | `iap2loc-macos-arm64-bundled.dmg` | `iap2loc-macos-arm64.dmg` | Bluetooth のアクセス許可、対象の iPhone・iPad への接続 |
| macOS Intel | `iap2loc-macos-x64-bundled.dmg` | `iap2loc-macos-x64.dmg` | Bluetooth のアクセス許可、対象の iPhone・iPad への接続 |
| Android 8.0+ | `iap2loc-android-bundled.apk` | `iap2loc-android.apk` | Bluetooth 対応。初回ガイドに従って権限設定とペアリングを完了 |

リポジトリには MFi の秘密鍵や証明書は一切含まれていません。bundled 版のインストーラーは内蔵アイデンティティを使用します。iOS bundled 版でもご自身のアイデンティティをインポートでき、必要なファイルがすべて揃ったインポート済みアイデンティティが優先されます。各プラットフォームの配布物は、それぞれの Release に添付されているファイルをご確認ください。

デスクトップ版にはランタイムが含まれており、.NET を別途インストールする必要はありません。macOS パッケージは ad-hoc 署名で、Apple Developer ID による公証は行っていません。配布元を信頼できる場合は、システム設定の「プライバシーとセキュリティ」で起動を許可してください。

> [!IMPORTANT]
> **iOS アプリの最低対応バージョンと、接続先デバイスの互換性は別の要件です。** 本体で動作するアプリは iOS 16+ が必要ですが、外部クライアントはより古い iOS デバイスにも接続できます。プロジェクトには iPhone 6（iOS 12.5.8）、iPhone 11（iOS 26.6）、iPhone 17（iOS 27.0）でのテスト記録があります。実際の利用可否はデバイス、システムバージョン、接続状態に依存します。
>
> iOS 26 以降では[位置情報キャッシュの更新](#位置情報を開始してもシステム上の位置が変わらない場合)が必要になることがあります。また、Wi-Fi やモバイルデータ通信を有効にすると、ルートシミュレーションが採用されなくなる場合があります。

## クイックスタート

### iPhone・iPad 本体で位置情報を変更する

1. **アプリをインストール**：`iap2loc-ios-bundled.ipa` を優先してダウンロードし、再署名して iPhone・iPad にインストールします。
2. **初回ガイドを完了**：免責事項を読み、位置情報へのアクセスを許可します。bundled 版は既定で内蔵アイデンティティを使用しますが、ご自身のアイデンティティもインポートできます。
3. **目的地を選択**：地図をタップするか、場所を検索します。移動をシミュレートする場合は「ルート」モードに切り替え、ルートを描くかインポートします。
4. **位置情報を開始**：パラメーターを調整して「位置情報を開始」をタップし、ステータスとシステムの青い点を確認します。接続や認証の成功だけでは、システムに位置情報が採用されたとは限りません。
5. **シミュレーションを終了**：「位置情報を停止」をタップします。ルートモードでは、位置情報セッションを維持したまま移動のみを一時停止することもできます。

### Windows・macOS・Android から iPhone・iPad に接続する

1. **クライアントをインストール**：対応する bundled 版を優先してください。Windows では EXE を実行し、macOS では DMG 内のアプリを Applications にドラッグします。Android では APK をインストールし、ガイドに従って権限を許可します。
2. **接続を準備**：bundled 版は内蔵アイデンティティを使用します。システムの Bluetooth 設定で iPhone・iPad をペアリングします。macOS では、同じ Apple ID を使用するデバイスへの直接接続も試せます。
3. **コンソールを開く**：デスクトップ版の起動後、<http://127.0.0.1:8737/> にアクセスします。Android ではアプリ内のコンソールを使用します。
4. **デバイスを追加**：対象の iPhone・iPad を選び、接続と認証が完了したことを確認します。
5. **位置を適用**：地図上で地点を選ぶか、「ルート」モードで GPX をインポートします。パラメーターを調整して「変更を適用」を押し、iPhone・iPad 上の実際の位置を確認します。

同じ LAN 内の別のデバイスからも、ポートに接続可能であれば `http://<クライアント実行デバイスの IP>:8737/` でコンソールにアクセスできます。

### 位置情報を開始してもシステム上の位置が変わらない場合

iOS は衛星、Wi-Fi、モバイルネットワーク、アクセサリなどの位置情報を統合します。位置情報源を切り替える際は、対象の iPhone・iPad で次の手順を試してください。

1. Wi-Fi、モバイルデータ通信、位置情報サービスをオフにし、約 10 秒待ちます。
2. 位置情報サービスだけをオンに戻し、iap2loc の位置情報セッションは実行したままにします。
3. システムの「マップ」を開き、青い点が指定した位置に近いか確認します。
4. 安定したら先に Wi-Fi をオンにし、続いてモバイルデータ通信を戻しながら位置を確認します。

繰り返しても変わらない場合や、マップに大きな位置範囲の円しか表示されない場合は、上記のサービスをオフにしてデバイスを再起動し、再接続して目的地を設定し直してください。iOS 本体モードではアプリを再起動し、外部クライアントでは Bluetooth を再接続します。

## 機能比較

クロスプラットフォームクライアントには Windows・macOS・Android が含まれます。プラットフォームごとの対応状況を以下に示します。

| 機能 | iOS | Windows | macOS | Android |
| --- | :---: | :---: | :---: | :---: |
| クライアントの種類 | 本体で動作するネイティブアプリ | デスクトップクライアント + Web コンソール | デスクトップクライアント + Web コンソール | Android アプリ + Web コンソール |
| 同じ iPhone・iPad 本体の位置情報を変更 | ✅ | ❌ | ❌ | ❌ |
| Bluetooth 経由で別の iPhone・iPad を操作 | ❌ | ✅ | ✅ | ✅ |
| Web コンソール / LAN アクセス | ❌ | ✅ | ✅ | ✅ |
| 複数デバイスの接続管理 | ❌ | ✅ | ✅ | ✅ |
| 地図での地点選択 / 場所検索 / 座標入力 | ✅ | ✅ | ✅ | ✅ |
| 地点のお気に入り登録 | ✅ | ✅ | ✅ | ✅ |
| ルート全体の保存と復元 | ✅ | ❌ | ❌ | ❌ |
| 標高 / 精度 / ランダム位置ずれの設定 | ✅ | ✅ | ✅ | ✅ |
| 地図の連続タップでルート作成 / GPX インポート | ✅ | ✅ | ✅ | ✅ |
| 手描きルート | ✅ | ❌ | ❌ | ❌ |
| Apple マップによる道路経路の検索 | ✅ | ❌ | ❌ | ❌ |
| 一定速度 / GPX タイムスタンプでの再生 | ✅ | ✅ | ✅ | ✅ |
| 速度の揺らぎ / リアルなカーブ減速 | ✅ | ❌ | ❌ | ❌ |
| ルートのループ / 終点で停止 | ✅ | ✅ | ✅ | ✅ |
| 進行位置のドラッグ / 移動のみの一時停止 | ✅ | ❌ | ❌ | ❌ |
| システムの位置情報源 / 採用状況の確認 | ✅ | ❌ | ❌ | ❌ |
| 互換性のある JSON 設定とお気に入り | ✅ | ✅ | ✅ | ✅ |
| アプリ内の初回ガイド | ✅ | ❌ | ❌ | ✅ |
| コマンドライン / スクリプト操作 | ❌ | ✅ | ✅ | ❌ |

詳しい使い方は [iOS ガイド](README-iOS.md)、[Android ガイド](README-Android.md)、[macOS の説明](README-macOS.md)をご覧ください。

## コマンドライン

デスクトップクライアントは、スクリプト操作やプロトコル診断のためのコマンドラインインターフェースを備えています。

<details>
<summary>コマンド例とオプションを表示</summary>

Windows の実行ファイルがあるディレクトリ、または macOS アプリの `Contents/MacOS` ディレクトリから、実際の実行ファイル名で呼び出してください。

```bash
./iap2loc devices
./iap2loc serve --port 8737
./iap2loc run --transport bt --mac AA:BB:CC:DD:EE:FF --lat 31.2304 --lon 121.4737
./iap2loc run --transport bt --mac AA:BB:CC:DD:EE:FF --probe -v
./iap2loc run --transport tcp --host 127.0.0.1 --port 12345 --lat 31.2304 --lon 121.4737
./iap2loc inspect-identity --identity ./identity
```

| オプション | 用途 |
| --- | --- |
| `--lat`, `--lon` | 目的地の緯度・経度 |
| `--alt`, `--speed`, `--bearing`, `--accuracy` | NMEA の追加フィールド |
| `--quality`, `--satellites` | GGA 品質と衛星数。既定値は 1 / 8 |
| `--rate` | 既定の送信間隔（ミリ秒）。デバイスの購読値を優先 |
| `--identity` | MFi アイデンティティのディレクトリ |
| `--config` | 設定ファイルのパス。既定はプログラムディレクトリ内の `iap2loc.json` |
| `--fixed-identity`, `--fixed-adapter` | 対応するアイデンティティまたはアドレスのランダム化を無効化 |
| `--probe`, `-v` | 識別の探査のみ実行、詳細なプロトコルログ |

`--sentences` は削除されています。現在は GGA/RMC のみを送信します。

</details>

## MFi アイデンティティとセキュリティ

リポジトリには MFi の秘密鍵や証明書は一切含まれていません。MFi 認証には正規に取得したアクセサリのアイデンティティが必要です。bundled ビルドは内蔵アイデンティティを使用します。ご自身で管理する場合のファイル構成は次のとおりです。

```text
identity/
├── identity.pk8       # PKCS#8 DER 形式の P-256 秘密鍵
└── certificate.p7b    # アクセサリの証明書チェーン
```

iOS・Android ではアプリ内でインポートでき、デスクトップでは `--identity ./identity` でディレクトリを指定できます。

設定とお気に入りは `iap2loc.json` に保存し、MFi アイデンティティのファイルは別に管理します。アクセサリ名、シリアル番号、アドレス関連の設定はアクセサリの識別に使用するもので、実際の Bluetooth ハードウェアアドレスを変更するものではありません。**鍵、証明書、設定内の秘密情報、実デバイスのログを GitHub にコミットしないでください。**

## ソースからのビルドと CI

```bash
dotnet build Iap2Loc.csproj -c Release
# Windows：自己完結型の単一ファイル
dotnet publish Iap2Loc.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:EnableCompressionInSingleFile=true -o dist
# macOS：対応するアーキテクチャの Mac でリポジトリのスクリプトを実行
bash scripts/package-macos.sh arm64 dist/iap2loc-macos-arm64.dmg
# Intel Mac では x64 に変更
# Android：JDK 17+ と Android SDK が必要。README-Android.md を参照
cd android && ./gradlew :core:test :app:assembleRelease
# iOS：macOS と Xcode 15+ が必要。README-iOS.md を参照
brew install xcodegen && ./scripts/generate-ios-project.sh
```

macOS のパッケージ作成には Xcode Command Line Tools（`clang`、`xcrun`）も必要です。各プラットフォームは GitHub Actions でビルドします。

- [macOS ワークフロー](.github/workflows/macos.yml)：ARM64 と Intel のパッケージを作成し、DMG をマウントしてスモークテストを実行します。
- [Android ワークフロー](.github/workflows/android.yml)：単体テストと相互運用テスト、APK のビルド、エミュレーターでのスモークテストを実行します。
- [iOS ワークフロー](.github/workflows/ios.yml)：Xcode プロジェクトを生成し、未署名 IPA を作成します。既定ではコアと起動のスモークテストのみを実行します。完全な単体テスト、C# ゴールデンベクターとの比較、UI 回帰テストは `debug` を明示的に有効にした場合のみ実行します。

通常のブランチ push・PR では Actions Artifact を生成し、Release は作成しません。シミュレーターや CI の成功は、実際の iPhone・iPad がアクセサリの位置情報を採用したことを意味しません。効果は実機で確認してください。

### タグによる自動リリース

コードを push した後、新しいワークフローを含むコミットにバージョンタグを作成して push します。例：

```bash
git tag v0.3.0
git push origin v0.3.0
```

上記のバージョン番号は例です。公開時には未公開の新しい番号を使用してください。[統合リリースワークフロー](.github/workflows/release.yml) は Windows、macOS の 2 アーキテクチャ、Android、iOS のビルドを並列で呼び出します。設定された検証がすべて成功し、Android が正式な署名を使用していることを確認した後に、ドラフト Release を作成します。5 つのインストーラーが揃っていることを確認すると自動公開し、リリースノートは GitHub が生成します。iOS は既定でスモークテストのみを実行し、完全な単体・UI テストには `debug` の明示的な有効化が必要です。同じタグの公開処理は直列で実行し、通常のブランチ CI によってキャンセルされません。

タグは `v` 接頭辞付きの SemVer に従います。`v0.3.0` は正式版、`v0.3.0-rc.1`、`v0.3.0-beta.1`、`v0.2.1-android` はプレリリースの例です。`+build.1` のようなビルドメタデータにも対応します。不正な形式は各プラットフォームのビルド開始前にエラーになります。

| プラットフォーム | インストーラー |
| --- | --- |
| Windows | `iap2loc-windows-x64.exe` |
| macOS | `iap2loc-macos-arm64.dmg`、`iap2loc-macos-x64.dmg` |
| Android | `iap2loc-android.apk` |
| iOS | `iap2loc-ios.ipa`（未署名、再署名が必要） |

Release には上記のファイルを直接添付し、IPA の追加圧縮や個別の SHA256 ファイルの添付は行いません。ビルドとアップロード前の整合性検証は引き続き行い、内部のチェックサム一覧は Actions Artifact に保存します。

Android の公開には [4 つの APK 署名 Secrets](README-Android.md#签名与-ci) の設定が必要です。リポジトリには MFi の秘密鍵や証明書は一切含まれていません。公開にはリポジトリの `GITHUB_TOKEN` を使用し、追加の PAT は不要です。関連する PR では設定の検証と模擬リリースのテストを実行し、実際のアイデンティティや Release の作成は行いません。

環境、署名設定、アップロードの一時的な失敗時は、Actions で失敗したジョブを再実行するか、**Release all platforms → Run workflow** で既存のタグを指定して再ビルドできます。アップロード中断時はドラフトを残し、再実行で不足ファイルを補って公開します。公開済みで添付ファイルが揃っている場合は重複公開をスキップし、公開済みで不足がある場合は停止して手動対応を求めます。コードを修正する場合は公開済みタグを移動せず、新しいタグを作成してください。Artifact の保存期限が切れている場合は全ビルドの再実行が必要です。

手動での Release 公開や単一プラットフォームのワークフロー再実行も、既存 Release に対応するファイルを添付するために引き続き利用できます。タグによる自動公開はビルドを直接呼び出すため、完了後に重複したビルドは起動しません。

## トラブルシューティング

| 症状 | 確認する項目 |
| --- | --- |
| macOS でデバイスが見つからない | システムの Bluetooth 権限、ペアリング、IOBluetooth による列挙 |
| デバイスは見つかるが接続できない | SDP が iAP2 UUID を公開しているか、RFCOMM チャネルが利用可能か |
| Identification が拒否される | `--probe -v` で識別メッセージを確認 |
| Authentication が失敗する | 正規の MFi アイデンティティファイルと証明書チェーン |
| iOS 本体モードを開始できない | 設定の仮想アクセサリエンドポイント診断、ファイルの不足、秘密鍵と証明書の一致 |
| 開始済み・認証済みでも位置が変わらない | システムの位置情報源と目的地までの距離を確認し、[キャッシュの更新](#位置情報を開始してもシステム上の位置が変わらない場合)を試す |
| LAN からコンソールにアクセスできない | ファイアウォールでポート 8737 が許可されているか、同じサブネットか |
| Actions は成功したが Releases に DMG がない | 通常のブランチビルドは Artifact のみ。タグ公開は全プラットフォームの成功が必要。Release all platforms の公開ジョブとドラフト状態を確認 |

## ライセンスと謝辞

本ソフトウェアの使用は、[免責事項](ios/iap2loc/Resources/disclaimer.md)を読み、同意したものとみなされます。

本プロジェクトは [GPL-3.0](LICENSE) に従います。バイナリを配布する際は、ライセンスとソースコード提供義務を遵守してください。

実装のアイデアは [DiPlay](https://github.com/shihabal3amri/DiPlay) と [WinPlay](https://github.com/Roylyl/WinPlay) を参考にしています。両プロジェクトとコミュニティの情報共有に感謝します。

[Linux Do コミュニティ](https://linux.do/)
