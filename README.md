# AnkiNote

手書きノート・プリント・PDF の色付き文字やマーカーをマスクして暗記学習する iOS アプリ。

- 対応 OS: iOS 17 以上(iPhone)
- 技術: Swift / SwiftUI / SwiftData / PDFKit / Vision / VisionKit / Core Image
- ビルド: [ios-builder](https://github.com/MobAI-App/ios-builder)(GitHub Actions の macOS ランナー)

## ビルド

```powershell
builder ios build --unsigned   # IPA を dist/ に出力
builder ios share              # シミュレータで確認(MobAI)
```

## 学習画面のマスク

隠した部分は設定色で縁取り、内側は明るい不透明色で覆います。答えを表示すると、枠の内側に設定色がうっすら残ります。自動検出と手動のマスクで共通です。書き出し時は従来どおり、隠した部分を設定色で塗りつぶします。

macOS でプロジェクト直下から配色と枠幅を確認できます。

```sh
cat AnkiBeta/Models/MaskPalette.swift Tests/MaskAppearanceRegression.swift | xcrun swift -
```

## スキャン取り込みの明るさ補正

スキャン取り込みでは、保存時と同じ解像度・向き・自動トリミング範囲で標準補正を評価します。明るさが少し上がっても紙面の大部分が暗い場合や、影が広く黒く潰れる場合は、元画像から場所ごとの明るさを推定します。補正方式はプレビューと保存で共通です。「そのまま」を選ぶとこの補正も外れます。PDF は従来の処理を使います。

macOS でプロジェクト直下から次のコマンドを実行すると、通常の白い紙面や色付き画像の判定、`bugs_report` の 2・2-2 の明るさとコントラスト、4-1・4-2 の補正判定を確認できます。

```sh
cat AnkiBeta/Scan/ScanLighting.swift Tests/ScanLightingRegression.swift | xcrun swift -
```

## 赤文字の自動検出

上下の赤文字がつながって検出された場合、行間の赤い画素の少なさを手がかりに行を分け、左右端を各行ごとに求めます。黒い括弧のような細く背の高い線の左右も別のマスクに分けます。既存ページで反映するには「前回の自動検出マスクを置き換える」をオンにして再検出します。

macOS でプロジェクト直下から次のコマンドを実行すると、二行の分割、行頭・行末の黒文字、黒い括弧、赤い括弧、空白、短い点、複数の区切りを確認できます。

```sh
cat AnkiBeta/Detection/RedTextBoundary.swift Tests/RedTextBoundaryRegression.swift | xcrun swift -
```

## 青マーカーの自動検出

暗く写った水色と補正後の鮮やかな水色も検出します。上下のマーカーが斜めに並び、外接する長方形が少し重なる場合でも、別の行として扱います。青ペンも選択している場合は、青マーカーで覆った範囲を青ペンの検出から除外します。

macOS でプロジェクト直下から次のコマンドを実行すると、`bugs_report` の bug1・bug2・bug3 の元画像を使って、青マーカー単独・青ペン併用・自動選択の検出結果を確認できます。

```sh
cat AnkiBeta/Detection/RedTextBoundary.swift AnkiBeta/Detection/ColorDetector.swift Tests/BlueMarkerRegression.swift | xcrun swift -
```
