# iOS IPA ビルド手順（Music Like）

## 生成する IPA について

このリポジトリの GitHub Actions と、以下のターミナル手順で作成するのは**署名なし IPA**です。App Store 配布や iPhone への直接インストールには使えません。AltStore などを使う場合も、インストール時に有効な署名が必要です。

署名付き IPA を作るには、Apple Developer の署名・プロビジョニング設定が必要です。無料 Apple ID での個人利用は可能ですが、App Store 配布には Apple Developer Program への加入が必要です。

## GitHub Actions でビルドする

`workflow_dispatch` を設定した `Build iOS IPA (Unsigned)` ワークフローを使います。ファイル名はブランチにより異なる場合があります。

1. ビルドしたいコミットを GitHub のブランチに push する。
2. GitHub の `Actions` タブで `Build iOS IPA (Unsigned)` を開く。
3. `Run workflow` からブランチを選択し、実行する。
4. 成功した実行画面の `Artifacts` から `ios-ipa` をダウンロードし、ZIP を展開する。

このワークフローは macOS ランナー上で Flutter と CocoaPods の依存関係を解決し、署名なしで iOS アプリをビルドして IPA にパッケージします。`pubspec.yaml` では、`google_mobile_ads` の iOS 依存を CocoaPods で解決するため、Swift Package Manager を無効にしています。Apple の署名証明書や GitHub Secrets は不要です。

## VS Code の GitHub Actions 拡張機能からビルドする

GitHub Actions 拡張機能を使って、VS Code から手動ワークフローを起動し、実行状況とログを確認できます。拡張機能から実行する場合も、ビルド対象の変更が GitHub のブランチに push 済みである必要があります。ローカルにだけある変更はビルドされません。

1. VS Code でこのリポジトリを開き、GitHub アカウントでサインインする。拡張機能から GitHub Actions へのアクセスを求められた場合は許可する。
2. 左のアクティビティ バーから `GitHub Actions` を開く。
3. `Workflows` にある `Build iOS IPA (Unsigned)` を選び、表示される実行アイコンまたはコンテキストメニューの `Trigger workflow` を実行する。
4. ブランチ選択が表示されたら、ビルドしたい push 済みのブランチを選んで起動する。
5. `Runs` で実行状態を確認する。失敗した場合は実行を開き、失敗した Job / Step のログを確認する。
6. 成功したら実行ページを GitHub で開き、`Artifacts` の `ios-ipa` をダウンロードする。

この拡張機能はワークフローの起動・状態確認・ログ閲覧に使います。生成された IPA は実行ページの Artifact から取得します。手動起動の項目が表示されない場合は、ワークフローが GitHub の既定ブランチに push 済みで、`on: workflow_dispatch` が設定されていることを確認してください。

## macOS のターミナルから手動でビルドする

### 必要な環境

- macOS と Xcode（Xcode のライセンス同意・初期設定を完了しておく）
- Flutter SDK（stable チャンネル）
- CocoaPods

Xcode と Flutter をセットアップした後、ターミナルでツールが認識されることを確認します。

```sh
xcode-select -p
flutter doctor -v
pod --version
```

### 署名なし IPA を作る

このプロジェクトでは `pubspec.yaml` で Swift Package Manager を無効にし、iOS プラグインを CocoaPods で解決します。リポジトリのルートディレクトリで、次のコマンドを順番に実行します。

```sh
flutter clean
flutter pub get
cd ios
pod install
cd ..
flutter build ios --release --no-codesign
```

`Runner.app` を IPA 形式にパッケージします。

```sh
(
  set -e
  PROJECT_ROOT="$PWD"
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  mkdir -p "$TMP_DIR/Payload" "$PROJECT_ROOT/build/ios/ipa"
  cp -R "$PROJECT_ROOT/build/ios/iphoneos/Runner.app" "$TMP_DIR/Payload/"
  rm -f "$PROJECT_ROOT/build/ios/ipa/MusicLike-unsigned.ipa"
  (cd "$TMP_DIR" && /usr/bin/zip -qr "$PROJECT_ROOT/build/ios/ipa/MusicLike-unsigned.ipa" Payload)
)
```

生成先は `build/ios/ipa/MusicLike-unsigned.ipa` です。`flutter build ios` が失敗した場合、後続のパッケージ化コマンドは実行しないでください。

### 署名付き IPA が必要な場合

1. `ios/Runner.xcworkspace` を Xcode で開く。
2. `Runner` ターゲットの `Signing & Capabilities` で `Team` を選び、自分が使える一意な `Bundle Identifier` を設定する。現在の設定値 `com.example.flutterApplication4` はサンプル値です。
3. Apple Developer アカウントと配布先に応じた署名・プロビジョニング設定を行う。
4. リポジトリのルートで `flutter build ipa --release` を実行する。必要に応じて Xcode で作成した `ExportOptions.plist` を指定する。

```sh
flutter build ipa --release
# ExportOptions.plist を使う場合:
flutter build ipa --release --export-options-plist="$HOME/ExportOptions.plist"
```

通常の出力先は `build/ios/ipa/` です。App Store Connect 用と端末テスト用では必要な配布方式・プロビジョニングが異なるため、Xcode の署名設定と書き出し方式を確認してください。

## トラブルシューティング

- `pod install` で失敗する: `flutter pub get` を先に実行し、Xcode と CocoaPods が利用可能か確認する。
- `No Podfile found` と表示される: `ios/Podfile` が存在するか確認し、リポジトリの変更を取得する。
- `Unable to find a specification for webview_flutter_wkwebview depended upon by google_mobile_ads` と表示される: `pubspec.yaml` で `flutter.config.enable-swift-package-manager: false` を設定し、`flutter clean`、`flutter pub get` の後に `cd ios && pod install` を実行する。このエラーでは CocoaPods spec repo の更新ではなく、Swift Package Manager を無効にする必要がある。古い Flutter で設定キーの移動を促すエラーが出た場合も、ログに表示された新しい設定形式を使用する。
- `Build iOS (no codesign)` でDevelopment Team / Provisioning Profileを要求される: 署名なしビルドではDevelopment Teamを追加せず、`--no-codesign` が指定されていることを確認する。このメッセージだけでは原因を特定できない場合があるため、詳細が必要なら `flutter build ios --release --no-codesign --verbose` で最初のコンパイルエラーを確認する。
- `'RepeatMode' is imported from both` と表示される: Flutter SDKが追加した同名型とアプリの再生モード型の衝突です。修正済みのブランチをビルド対象にし、`flutter pub get` 後に再ビルドしてください。
- 署名関連で失敗する: 署名なしビルドでは `--no-codesign` を指定する。署名付きビルドでは Bundle Identifier、Team、証明書、プロビジョニングを確認する。
- IPA はできたが端末へ入れられない: 署名なし IPA はそのままインストールできない。利用する配布方法に対応した署名を行う。
