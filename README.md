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
