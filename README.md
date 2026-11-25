# AnkiBeta

手書きノート・プリント・PDF の色付き文字やマーカーをマスクして暗記学習する iOS アプリ。

- 対応 OS: iOS 17 以上(iPhone)
- 技術: Swift / SwiftUI / SwiftData / PDFKit / Vision / VisionKit / Core Image
- ビルド: [ios-builder](https://github.com/MobAI-App/ios-builder)(GitHub Actions の macOS ランナー)

## ビルド

```powershell
builder ios build --unsigned   # IPA を dist/ に出力
builder ios share              # シミュレータで確認(MobAI)
```

## マイルストーン

| 段階 | 内容 |
|---|---|
| M0 | プロジェクトひな形、ビルド確認 |
| M1 | 画像・PDF 取り込み、縦スクロール、ズーム、手動マスク、表示切替 |
| M2 | 状態の保存・復元、フォルダ・ファイル管理 |
| M3 | 赤・オレンジ・青マーカーの自動検出、手動修正 |
| M4 | カメラ・スキャン補正、結合/別々の取り込み |
| M5 | 大量ページ最適化、検出精度改善 |
