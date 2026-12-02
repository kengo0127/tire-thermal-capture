# タイヤ熱画像 自動撮影アプリ（PoC）

iPhone + FLIR ONE Pro で、タイヤを自動検知したときに RGB 画像と熱画像を端末内に保存する iOS アプリです。

- 検知: YOLOE（テキストプロンプト `tire`, `wheel` を焼き込んだ Core ML モデル）。学習やアノテーションは不要です。
- 撮影: FLIR ONE Pro の可視光カメラで検知し、同じフレームの熱画像を保存します。
- 保存: iPhone 内のみ（「ファイル」アプリ →「このiPhone内」→「タイヤ熱画像」→ `captures/yyyyMMdd/`）。
  - サーバーやクラウドへの送信機能はありません。iCloud バックアップの対象からも外しています。

## 保存されるファイル

| ファイル | 内容 |
|---|---|
| `20261202_153000_rgb.jpg` | 可視光画像 |
| `20261202_153000_thermal.jpg` | 熱画像（FLIR 放射 JPEG。FLIR Thermal Studio などで画素ごとの温度を読み出せる） |
| `20261202_153000_thermal_view.jpg` | 熱画像（確認用の色付き画像） |
| `captures.csv` | 撮影日時、検知ラベル、信頼度、最高・最低・平均温度(℃)、ファイル名 |

## 画面と動作

- プレビューは常時表示されます。Start を押すと自動撮影を開始し、Stop で停止します。
- 検知の信頼度が閾値以上のとき撮影します。撮影したあとは「間隔」秒のあいだ撮影しません。閾値と間隔はスライダーで調整できます。
- カメラ切替:
  - 「FLIR ONE」: 本番用です。
  - 「iPhoneカメラ(テスト)」: FLIR なしで検知と保存の動作を確認するためのモードです。熱画像は保存されません。

## ビルド方法（Mac なし・Windows のみ）

GitHub Actions の macOS 環境でビルドし、Windows の Sideloadly で iPhone にインストールします。

### 1. FLIR SDK を非公開リポジトリに置く（初回のみ）

1. Teledyne FLIR の開発者サイトで登録し、**FLIR Thermal SDK for Mobile（iOS）** をダウンロードします。
2. GitHub で **Private** リポジトリ `flir-thermal-sdk-private` を作り、SDK（zip のままでも可）をアップロードします。
3. GitHub → Settings → Developer settings → Fine-grained personal access token を作ります。
   - 対象リポジトリ: `flir-thermal-sdk-private` のみ
   - 権限: Contents: Read-only
4. このリポジトリの Settings → Secrets and variables → Actions に、次の 2 つを登録します。
   - `FLIR_SDK_TOKEN`: 3 で作ったトークン
   - `IPA_PASSWORD`: 任意のパスワード（ビルド成果物の 7z を暗号化するため）

> FLIR SDK は再配布が制限されているため、この公開リポジトリには含めません（`.gitignore` で `Vendor/` を除外しています）。

### 2. ビルド

`main` に push するか、Actions タブで **build-ios** を手動実行します。完了すると Artifacts に `TireThermal-ipa`（`TireThermal.7z`）ができます。保持期間は 3 日です。

### 3. iPhone へインストール（Windows）

1. 次の 2 つをインストールします。
   - [Sideloadly](https://sideloadly.io/)
   - iTunes（Microsoft Store 版ではなく、Apple サイトの Windows 版）
2. `TireThermal.7z` を 7-Zip で展開します（`IPA_PASSWORD` を入力）。
3. iPhone を USB で PC に接続し、Sideloadly に `TireThermal.ipa` をドラッグします。無料の Apple ID を入力して Start を押します。
4. iPhone 側で次の設定をします。
   - 設定 → プライバシーとセキュリティ → **デベロッパモード** をオンにします（再起動あり）。
   - 設定 → 一般 → VPN とデバイス管理 → 自分の Apple ID を「信頼」します。

**無料 Apple ID の制約:** 7 日でアプリが起動しなくなります。その場合は Sideloadly で再インストールしてください（撮影データは残ります）。

## モデルの書き出し（再現手順）

```bash
pip install ultralytics coremltools
python scripts/export_yoloe.py --classes tire,wheel
# → models/yoloe_tire.mlpackage
```

CI が自動で実行します。`scripts/export_yoloe.py` を変更するとモデルを作り直します。

## ライセンス

- **Ultralytics YOLOE: AGPL-3.0**。このアプリのソースコードは公開しています。配布や商用化する場合は再確認が必要です。
- **FLIR Thermal SDK for Mobile**: Teledyne FLIR のライセンス条件に従います（このリポジトリには含めていません）。
