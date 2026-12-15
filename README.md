# タイヤ熱画像 自動撮影アプリ（PoC）

iPhone + FLIR ONE Pro で、タイヤを自動検知したときに RGB 画像と熱画像を端末内に保存する iOS アプリです。

- 検知: iOS 標準の画像分類（Vision の `VNClassifyImageRequest`）で、タイヤ系ラベル（tire / wheel 等）の信頼度を判定します。学習やアノテーションは不要で、外部モデルやオープンソースライブラリは使いません。枠（Bounding Box）は、iOS 標準の顕著物体検出（`VNGenerateObjectnessBasedSaliencyImageRequest`）で候補を出し、各枠の内側を同じ画像分類にかけて、枠ごとの信頼度を求めます。車が写ると候補が車体全体になりやすいため、最大の候補の内側をタイヤくらいの大きさの区画（候補の短辺の半分、最大 16 区画、横長の候補は下側 60% のみ）に分けて分類し、信頼度が閾値以上の区画をつなげてタイヤ 1 本ごとの枠にします。見つからなければ候補の枠をそのまま使います。
- 撮影: FLIR ONE Pro の可視光カメラで検知し、同じフレームの熱画像を保存します。
- 保存: iPhone 内のみ（「ファイル」アプリ →「このiPhone内」→「タイヤ熱画像」→ `captures/yyyyMMdd/`）。
  - サーバーやクラウドへの送信機能はありません。iCloud バックアップの対象からも外しています。

## 保存されるファイル

| ファイル | 内容 |
|---|---|
| `20261202_153000_rgb.jpg` | 可視光画像 |
| `20261202_153000_thermal.jpg` | 熱画像（FLIR 放射 JPEG。FLIR Thermal Studio などで画素ごとの温度を読み出せる） |
| `20261202_153000_thermal_view.jpg` | 熱画像（確認用。アイアン配色、測定枠・中心スポット・枠内最高温度の位置・カラーバー・温度を描き込み） |
| `measurements.csv` | 撮影日時、記録の種類（auto＝自動撮影 / manual＝手動記録）と自動撮影の条件を満たしていたか、撮影条件（手入力の距離 m・高さ m・角度°・メモ）、カメラの傾き（自動: 上下 pitch はマイナスが下向き、左右 roll は画面側から見て時計回りがプラス）、検知ラベル・信頼度（画像全体）、撮影判定に使った枠のラベル・信頼度・面積率(%)・位置（0〜1 正規化の x y 幅 高さ）、中心スポット温度、測定枠内の最高・平均・最低温度と最高温度の画素座標、画面全体の最高・平均・最低温度、熱画像サイズ、測定枠の位置、ファイル名 |

## 画面と動作

- プレビューは常時表示されます。カメラを認識すると画面中央に START のポップアップが出ます（再接続後・Stop 後も同様）。START で自動撮影を開始し、画面下の Stop で停止します。
- 撮影条件: 信頼度が閾値以上の枠のうち**最大の枠**について、タイヤ面積率[%] = 枠の面積 ÷ 画像全体の面積 × 100 が「面積」の閾値（初期値 5%）以上のとき撮影します。画面に常に写り込む遠くのタイヤではなく、手前を通る車両のタイヤを撮るためです。撮影したあとは「間隔」秒のあいだ撮影しません。閾値・面積・間隔はスライダーで調整できます（面積 0% で面積の条件は実質無効）。
- プレビューの枠: 緑の太線＝撮影条件を満たす枠、黄の太線＝判定対象の枠（面積不足）、黄の細線＝その他の閾値超え、灰色＝閾値未満、灰色の点線＝元の候補（車体など、参考表示）。FLIR 使用時は右上の可視光の小窓に表示されます。
- 「手動記録」ボタン: 撮影条件に関係なく、その瞬間の画像・温度・枠の値を記録します（カメラ認識中はいつでも押せます）。止まった車両で距離や角度を変えて試すときに使います。
- 撮影条件の入力欄（距離・高さ・角度・メモ）: 入力した値は次に変えるまで保持され、記録ごとに CSV に書かれます。傾きは自動で記録します。
- 同じ日のフォルダに旧版の CSV（列の構成が違う）がある場合は、列がずれないよう `measurements_2.csv`、`_3` … に記録します。CSV は BOM 付き UTF-8 で、Excel でそのまま開けます。
- カメラ切替:
  - 「FLIR ONE」: 本番用です。
  - 「iPhoneカメラ(テスト)」: FLIR なしで検知と保存の動作を確認するためのモードです。熱画像は保存されません。

## ビルド方法（Mac なし・Windows のみ）

GitHub Actions の macOS 環境でビルドし、Windows の Sideloadly で iPhone にインストールします。

### 1. FLIR SDK を非公開リポジトリに置く（初回のみ）

1. Teledyne FLIR の開発者サイトで登録し、FLIR Mobile SDK - Developer Hub から **Atlas iOS SDK の「iOS (Multiplatform xcframeworks)」**（`atlas-objc-sdk-ios-xcode16-<版>.zip`）をダウンロードします。
2. GitHub で **Private** リポジトリ `flir-thermal-sdk-private` を作り、**Releases** に新しいリリースを作って、その zip を添付します。
   - zip は 100MB を超えるため、通常のファイルとしては置けません。Release への添付は 1 ファイル 2GB まで置けます。
   - SDK を更新するときは、新しいリリースを作って新しい zip を添付します。CI は最新のリリースを使います。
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

## PC で画素ごとの温度を取り出す

`*_thermal.jpg`（FLIR 放射 JPEG）には、温度の元データと校正値が埋め込まれています。`tools/flir_to_csv.py` を使うと、画素ごとの温度（℃）を CSV に書き出せます。FLIR SDK は使いません。

```bash
pip install numpy pillow
python tools/flir_to_csv.py <撮影フォルダ または *_thermal.jpg> --png
# → *_thermal_temp.csv（画素ごとの温度）、*_thermal_temp.png（色付き確認画像）
```

- 保存される温度データは、センサー（160×120）の値を 480×640 に拡大したものです。そのため、最高・最低温度は `captures.csv`（SDK の計算値）と 1〜2℃ ずれることがあります。平均温度はほぼ一致します。
- 放射率など温度の計算条件は、撮影時の設定（既定値）を使います。

## その他の PC 用補助ツール（`tools/`）

| スクリプト | 用途 |
|---|---|
| `unzip_ipa_7z.py` | CI 成果物（パスワード付き 7z）を展開する（`pip install py7zr`） |
| `pull_captures.py` | USB 接続した iPhone から撮影データを PC にコピーする（`pip install pymobiledevice3`、Windows は iTunes が必要） |

どちらも PC 専用のツールで、アプリ本体には含まれません。pymobiledevice3 は GPL-3.0 のため、アプリや FLIR SDK とは組み合わせないでください。

## ライセンス

- **FLIR Thermal SDK for Mobile**: Teledyne FLIR の SDK ライセンス契約に従います（このリポジトリには含めていません）。
  - 第三者（顧客を含む）にアプリを配布する前に、FLIR の審査・承認が必要です（5.1 条）。
  - SDK は、コピーレフト型のオープンソース（GPL / AGPL など）と組み合わせられません（2.2 条(iii)）。そのため検知には、オープンソースのモデル（YOLO 等）ではなく iOS 標準の Vision を使っています。**GPL / AGPL のライブラリやモデルは追加しないでください。**
- **Apple Vision / SwiftUI / AVFoundation**: iOS SDK に含まれる標準フレームワークです。
