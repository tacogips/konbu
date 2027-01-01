# 入力の試験用ウィンドウ（サンプル）

Konbu を実際の画面で試し、録画するための小さな入力アプリです。台本に書いたキーを、自分のウィンドウの入力欄に打ちます。README の動画もこれで撮りました。Konbu 本体には含まれません。

| ファイル | 内容 |
|---|---|
| `window.m` | 普通の入力欄（NSTextView）。台本を打ち、結果を記録し、録画もできる |
| `web.m` | ブラウザの入力欄（WebKit）。欄の移動や入力ソースの切り替えを試す |
| `ghostty/` | Ghostty の新しいウィンドウに打ち、届いた文字を表示する |
| `source.swift` | 入力ソースの表示と切り替え |
| `steps.py` | 台本を作る。文章を変えるときはここを直す |
| `RECORDING.md`、`promo/` | 録画の手順、使ったプロンプト、動画の編集 |

## 使い方

Konbu を入力ソースに追加してから実行します。`window` と `web` は8秒間、Ghostty は5秒間、キーボードとマウスに触れずに待つと始まります。

```sh
samples/typing-window/build.sh
python3 samples/typing-window/steps.py bin/typing-window/steps

# 打って、結果を記録する
bin/typing-window/window bin/typing-window/steps/check-typing.txt bin/typing-window/check.log - 60
cat bin/typing-window/check.log

# 録画する（「-」の代わりに動画のファイル名を書く）
bin/typing-window/window bin/typing-window/steps/clip-live.txt bin/typing-window/clip.log bin/typing-window/clip.mov 60

# ブラウザの入力欄
bin/typing-window/web

# Ghostty に「れいぞう」と打ち、Return で決定する
samples/typing-window/ghostty/run.sh dev.tacogips.inputmethod.konbu.Kana 41 14 8 33 21 w1.0 36 w0.4 36
```

録画には「画面収録」、Ghostty には「アクセシビリティ」と「オートメーション」の許可を、実行するターミナルに与える必要があります。

- `window` は、途中でキーボードやマウスに触れるか、ほかのアプリが前に出ると止まり、入力ソースを元に戻します。キーはこのウィンドウにだけ送ります。
- `ghostty/run.sh` は、決まった題名のウィンドウが前にあるときだけキーを送ります。終わると入力ソースを元に戻します。

`window` の終了コードは、0 = 最後まで実行、2 = 引数やファイルの誤り、3 = 途中で停止、4 = 操作が続いていて始められなかった、です。

## 台本

1行に1つの操作を書き、項目はタブで区切ります。`#` で始まる行は読み飛ばします。

| 操作 | 内容 |
|---|---|
| `k` コード 修飾キー [表示] [秒] | キーを打つ。修飾キーは16進数（なしは `0`、Shift は `20002`）。表示は画面の下に出す文字 |
| `w` 秒 | 待つ |
| `s` 名前 | 文章、変換中の範囲、Konbu のウィンドウの位置を記録する |
| `i` 入力ソース | 入力ソースを切り替える |
| `t` 文字 | 見出しを出す |
| `set` 文字 | 入力欄の中身を置き換える |
| `all` | すべて選択する |
| `click` 番号 | その番号の文字をクリックする |
| `blur` / `focus` | 入力欄から離れる / 戻る |
| `shot` ファイル | このウィンドウの部分だけを画像にする |
| `pace` 秒 | キーの間隔（標準は 0.11） |
| `clearkeys` | 画面の下の表示を消す |

見た目は環境変数で変えられます。`FS` は文字の大きさ、`LS` は行間、`DY` は縦の位置、`DARK=1` は暗い背景です。`ASK=1` を付けると、入力欄が位置を聞かれたときの答えも記録します。
