# マスクの区切りの確認

赤文字の間に別の色の文字があれば、背景との色差と形を使って左右のマスクを分けます。青マーカーは、文字の上下にも青が続いていれば一つの帯として扱い、塗りが途切れたところに別の色の文字があれば分けます。別の色も検出対象にしている場合、その文字には独立したマスクが付くことがあります。

## 回帰テスト

macOS のプロジェクト直下で実行します。

```sh
cat AnkiBeta/Detection/RedTextBoundary.swift Tests/RedTextBoundaryRegression.swift | xcrun swift -
cat AnkiBeta/Detection/RedTextBoundary.swift AnkiBeta/Detection/ColorDetector.swift Tests/BlueMarkerRegression.swift | xcrun swift -
```

## 画面での確認

`bugs_report/bug4-*.jpg` はすでに赤い枠が描かれた画面です。元の教材を使い、赤文字を検出して次の箇所を一つずつ開きます。

- bug4-1 「有情」「輪廻転生」「転生相続」の間の黒い読点が見えたままになる。
- bug4-2 「モンゴル」「ブリヤート」「ブータン」の後の黒いコロンで左右が分かれる。
- bug4-3 青背景の白い開き括弧が「ラルンガルゴンパ」「四川」のどちらにも入らない。
- bug5 「2号」と次の行の「永住権」を別々に開閉でき、隣の黒文字にマスクがかからない。

既存ページでは「前回の自動検出マスクを置き換える」をオンにして再検出します。
