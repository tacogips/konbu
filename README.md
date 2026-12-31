<p align="center"><img src="app/icon/konbu.svg" width="180" alt="Konbu のアイコン（昆布のマスコット）"></p>

# Konbu

Mac 用の日本語 IME（日本語入力ソフト）です。打つだけで、変換キーを押さなくても文脈に合った漢字に変わります。

- **打つだけで変換**: 前後の文を小さな言語モデルが読み、文脈に合う候補を選びます。従来の Space 変換にも切り替えられます。
- **かな入力とローマ字入力**: どちらでも、打ったままの英数字と記号（`konbu`、`mp3`、`+`、`(ok)`）を候補から選べます。
- **かっこを打ちやすく**: 開いているかっこに合う閉じかっこが先頭に出ます。
- **変換ミスの見直し**: 文章を選んで「選択範囲をチェック」を選ぶと、怪しい箇所と候補を一覧にします。
- **この Mac の中だけで動作**: 打った文字を外部に送りません。通信するのは、モデルをダウンロードするときだけです。

## 必要なもの

- Apple シリコンの Mac
- macOS 27 以降

## インストール

```sh
brew install --cask tacogips/tap/konbu
```

1. **システム設定 → キーボード → テキスト入力 → 入力ソース → 編集… → ＋ → 日本語** を開き、使うものを追加します。
   - **Konbu romaji**: ローマ字入力
   - **Konbu kana**: かな入力（JIS 配列のかな）
   - **Konbu alphanumeric**: 英数字

   一覧に出ないときは次を実行するか、一度ログアウトしてログインし直してください。

   ```sh
   "$HOME/Library/Input Methods/Konbu.app/Contents/MacOS/konbu" --register
   ```

2. メニューバーの入力メニューから Konbu に切り替えます。
3. 入力メニューの **設定… → モデル** で **genmai-90M** をダウンロードします（通信量は約 360 MB）。モデルがなくても、辞書だけで変換できます。

更新は `brew upgrade --cask konbu` です。

削除するときは、先に入力ソースの一覧から Konbu を外します。

```sh
brew uninstall --cask konbu         # 設定とモデルは残る
brew uninstall --zap --cask konbu   # 設定とモデルも消す
```

## 使い方

| キー | 動作 |
|---|---|
| そのまま打つ | 少し手を止めると変換される |
| Return | 確定 |
| Space、↓、Control+N | 候補を開く、次の候補 |
| ↑、Control+P | 前の候補 |
| 数字 | その番号の候補を選ぶ |
| ←、→、Control+J、Control+K | 変換する語を移る |
| Control+F、Control+B | 変換する範囲を伸ばす、縮める |
| Control+H | 1文字消す |
| Escape、Control+G | 取り消す |
| Control+Backspace | 直前の確定を元に戻す |

- 1つのキーだけを打って Space を押すと、その英数字が先頭に出ます（かな入力の `か` なら `t`）。
- 英単語を確定すると、後ろに空白が1つ入ります。
- `かっこ`、`かぎかっこ`、`とじかっこ` と読みで打っても、かっこを選べます。

キーの割り当て、英語のあとの空白、句読点の種類、文脈として読む文字数などは **設定…** で変えられます。設定ファイルは `~/Library/Application Support/konbu/settings.json` です。すべての項目は [docs/settings.md](docs/settings.md) にあります。

### US キーボードでかな入力をする場合

Karabiner-Elements で US 配列を JIS 配列に見せているときは、設定の **かな入力の英数キー** を US にしてください。記号の候補が、キーに書かれた文字と合うようになります。

## モデル

| モデル | 特徴 | 変換後の大きさ | ライセンス |
|---|---|---|---|
| [genmai-90M](https://huggingface.co/subdiox/genmai-90M)（初期設定） | 軽くて速い | 約 76 MB | CC BY-SA 4.0 |
| [genmai-310M](https://huggingface.co/subdiox/genmai-310M) | 精度は少し高いが、メモリを多く使う | 約 336 MB | CC BY-SA 4.0 |

アプリにモデルは含まれません。別のモデルに対応させる方法は [docs/adapters.md](docs/adapters.md) を見てください。

## 仕組みと開発

変換エンジン、モデルの推論（Metal と CPU）、入力メソッド本体は [Odin](https://odin-lang.org/) で書かれています。画面には [gekko](https://github.com/tacogips/gekko) を使い、辞書は [Mozc](https://github.com/google/mozc) のデータから作っています。中心の処理は Lean 4 と Quint で検証しています。

- [docs/development.md](docs/development.md): ビルド、テスト、検証
- [docs/typing.md](docs/typing.md): 変換と候補の細かな動き
- [docs/install.md](docs/install.md): 手元でビルドしたアプリの入れ方と配布の手順
- [design-docs/design.md](design-docs/design.md): 設計
- [design-docs/measurements.md](design-docs/measurements.md): 精度、速さ、メモリの測定結果
- [docs/requirements-status.md](docs/requirements-status.md): 要件ごとの検証状況

## ライセンス

Konbu のソースコードは [MIT License](LICENSE) です。辞書データとモデルには、それぞれのライセンスがあります。[licenses/](licenses/README.md) を見てください。
