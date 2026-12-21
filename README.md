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

## スキャン取り込みの明るさ補正

写真の標準補正で灰色の紙面が暗いまま残る場合や、影の部分が広く黒く潰れる場合は、元画像から場所ごとの明るさを推定して補正します。「そのまま」を選ぶとこの補正も外れます。PDF は従来の処理を使います。

macOS でプロジェクト直下から次のコマンドを実行すると、通常の白い紙面や色付き画像の判定と、`bugs_report` の 2・2-2 の補正前後の明るさ・コントラストを確認できます。

```sh
cat AnkiBeta/Scan/ScanLighting.swift Tests/ScanLightingRegression.swift | xcrun swift -
```

## 赤文字の自動検出

赤文字の間に黒い括弧のような細く背の高い線がある場合、左右を別のマスクに分けます。既存のマスクは変更しません。

macOS でプロジェクト直下から次のコマンドを実行すると、黒い括弧、赤い括弧、空白、短い点、複数の区切りを確認できます。

```sh
cat AnkiBeta/Detection/RedTextBoundary.swift Tests/RedTextBoundaryRegression.swift | xcrun swift -
```
