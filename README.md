<p align="center"><img src="app/icon/konbu.png" width="160" alt="Konbu のアイコン（にっこり笑う、ぽっちゃりした昆布）"></p>

# Konbu

Mac 用の日本語 IME（日本語入力ソフト）です。変換キーを押さずにそのまま打つだけで、カーソル前後の文章から合う漢字を選びます。打った文字は Mac の外に一切送りません。

<p align="center">
  <a href="docs/media/konbu-promo.mp4"><img src="docs/media/konbu-promo.gif" width="800" alt="Konbu の紹介動画。打つだけで文章が変換され、日本語と英語を続けて打ち、誤変換をまとめて直す様子"></a><br>
  <a href="docs/media/konbu-promo.mp4">音楽つきの動画を見る（30秒）</a>
</p>

- **前後の文脈を見て自動で変換** — 「手紙をかく」なら「書く」、「油絵をかく」なら「描く」のように、小さな言語モデルが文脈に合う候補を選びます。従来の Space 変換にも切り替えられます。
- **ユーザ辞書から即時予測** — 入力中の語がユーザ辞書に一致すると、続きを変換中の文字のすぐ右に薄い文字と点線で即時表示し、`Tab` で確定できます（表示がないときの `Tab` は変換中なら確定してからアプリに渡り、未変換ならそのまま渡ります）。予測の候補は macOS のユーザ辞書（入力メニューの **ユーザ辞書を編集…** または **システム設定 → キーボード → ユーザ辞書**）と `~/.config/konbu/dictionary.toml` から読み込み、完全一致する語は `Space` の候補一覧の先頭にも「ユーザ辞書」として並びます。**設定…** でオン／オフできます。
- **よく選ぶ変換を優先** — 文脈で決まらない同音語や表記・人名で手動で選んだ変換を、次回から優先して表示します（文脈で明確に決まる場面では文脈が勝ちます）。記録は端末固有の鍵で指紋化し、文章や文脈は保存しません。**設定…** でオン／オフや記録の削除ができます。
- **日本語と英語を続けて打てる** — `imeの機能`、`このlaptopを買った` のような文を、入力モードを切り替えずに一気に打てます。どこが英語かを文脈から見分け、まわりの日本語も変換します。かな入力のほうが得意で、ローマ字入力では `ime`（いめ）のように日本語としても読める短い単語を見分けにくいことがあります。
- **英単語や記号もモードを切り替えずに候補へ** — ローマ字入力でもかな入力でも、`git`、`mp3`、`README.md`、`(ok)` のような英単語や記号をそのまま打って候補から選べます。英単語には `GITHUB`、`Github` のような大文字の形も候補に出ます。続けて打った英単語（`machinelearning` など）も `Space` で `machine learning` のように分かち書き候補を出せます。英単語を確定すると後ろに半角空白が1つ入ります（設定でオフにできます）。
- **開いたかっこに合わせて閉じる** — `「` や `（` を開いたあと閉じかっこを打つと、対応する閉じかっこが先頭に出ます。`かっこ`、`かぎかっこ`、`とじかっこ` と読みで打って選ぶこともできます。
- **書いた文章の誤変換をまとめて見直す** — 文章を選んで `Control+Shift+R`（またはメニューの **選択範囲をチェック**）を押すと、怪しい箇所と修正候補を一覧で表示し、直したあと元に戻すこともできます。
- **この Mac の中だけで完結** — 入力した文章や周囲のテキスト、利用者や Mac の情報は外部へ一切送信しません。ネットワークを使うのは、選んだ言語モデルのファイル（Hugging Face の固定 URL）を取得するときだけです。自動ダウンロードは設定でオフにできます。

## インストールと初期設定

- **動作環境**: Apple シリコン搭載 Mac / macOS 27 以降

```sh
brew install --cask tacogips/tap/konbu && konbu setup
```

`konbu setup` は次を一気に行います。

1. `Konbu.app` が起動しているか確認し、起動していなければ `open` で起動します（初回起動時は macOS の「Konbu はインターネットからダウンロードされたアプリケーションです」ダイアログが表示され、他のウィンドウの裏に隠れることがあります。ダイアログを確認して「開く」を選んでください）。
2. `Konbu.app` の登録と、macOS への入力ソース（**Konbu romaji** と **Konbu kana**）有効化要求を行います。
3. 初期設定の言語モデル **genmai-90M**（約 362 MB、変換後約 76 MB）をダウンロードします。
4. macOS の仕様によりプログラムからの有効化だけでは入力メニューに反映されないことがあるため、最後に **システム設定 → キーボード → テキスト入力 → 入力ソース → 編集…** での手順を表示します（端末から実行した場合はキーボード設定画面も開きます）。

- ローマ字だけ対象にする: `konbu setup --romaji`
- かな入力だけ対象にする: `konbu setup --kana`
- モデルのダウンロードを省く: `konbu setup --no-model`
- 何度実行しても安全です（済んでいる手順はそのまま表示します）

同じことは設定ウィンドウの **セットアップ** タブでもできます。`konbu settings` で開きます（Konbu が入力メニューにまだなくても開けます）。

- **Konbu 本体**・**入力ソース**（Konbu romaji と Konbu kana を別々に）・**モデル** の今の状態が並び、残っている項目にだけ **起動**・**追加**・**ダウンロード** のボタンが出ます。ボタンを押すまで何も始まりません。
- 足りないものがあればセットアップタブ、なければ設定タブが開きます。必ずセットアップタブで開くには `konbu settings --setup` を使います。すでに開いているときは、そのウィンドウが前面に出ます（タブは変わりません）。

`konbu setup` を省いた場合でも、初めて Konbu を使ったときに未導入の選択モデルをバックグラウンドで自動ダウンロードします（それまでは辞書だけで変換でき、完了すると再起動なしで切り替わります）。従量制・省データ回線や空き容量 2 GB 未満のときは待機し、**設定…** の **モデルの自動ダウンロード** でオフにできます。

### 入力ソースの追加と切り替え

`konbu setup` のあとにメニューバーへ Konbu が出ない場合や、`konbu setup` を使わずに手動で設定する場合は、次の手順で入力ソースを追加します。手動の場合は先に `open "$HOME/Library/Input Methods/Konbu.app"` でアプリ本体を起動しておきます（初回起動ダイアログが出たら「開く」を選びます）。

1. **システム設定 → キーボード → テキスト入力** を開き、**入力ソース** の **編集…** をクリックします。

   <img src="docs/media/setup-1-input-sources.png" width="540" alt="システム設定のキーボードにあるテキスト入力の欄と、入力ソースの「編集…」ボタン">

2. **＋** を押し、左の一覧で **日本語** を選びます。右の一覧から使う入力ソースを選び、**追加** をクリックします。ローマ字入力なら **Konbu romaji** だけ、かな入力なら **Konbu kana** だけ追加すれば足ります。一覧に出ないときは `konbu --register` を実行するか、ログアウトしてログインし直します（下の画像では追加済みのため両方グレー表示になっています）。

   <img src="docs/media/setup-2-add.png" width="540" alt="入力ソース追加画面。左で日本語を選び、右に Konbu kana と Konbu romaji が並び、右下に「追加」ボタンがある">

3. メニューバーの入力メニューから **Konbu romaji** または **Konbu kana** を選びます。同じメニューに **設定…** もあります。

   <img src="docs/media/setup-3-menu.png" width="260" alt="メニューバーの入力メニュー。Konbu romaji と Konbu kana が並び、一番下に「設定…」がある">

4. **設定…** を選ぶと設定ウィンドウが開き、**設定**・**キー**・**モデル**・**チェック**・**セットアップ** の各タブから変更できます。モデルを手動で入れる場合は **モデル** タブからダウンロードし、辞書だけで使う場合は **設定** タブでモデルを **なし** にします。

   <img src="docs/media/setup-4-settings.png" width="540" alt="Konbu の設定ウィンドウ（セットアップタブが加わる前の画面）。設定・キー・モデル・チェックの 4 つのタブと、設定タブの項目が表示されている">

### 再インストール後にうまく動かないとき

- **初回起動ダイアログで止まる**: macOS の「インターネットからダウンロードされたアプリケーションです」ダイアログが他のウィンドウの裏に隠れていることがあります。ウィンドウをどけて確認し、「開く」を選んでください。
- **入力メニューに Konbu が出ない**: 設定上は有効でも再インストール後にメニューから消えることがあります。**システム設定 → キーボード → テキスト入力 → 入力ソース → 編集…** で Konbu を **「−」で一度削除してから「＋」で追加し直す** とメニューに戻ります。
- **特定のアプリで入力・変換できない**: 再インストール前から開いていたアプリ（ターミナルなど）では新しい入力メソッドへ切り替わらないことがあります。入力ソースを一度 **ABC** に切り替えてから Konbu に戻し、それでも変わらなければアプリを再起動してください。

## 基本のキー操作

| キー | 動作 |
|---|---|
| そのまま打つ | 少し手を止めると自動で変換される（ライブ変換） |
| `Return` | 変換を確定する（候補一覧を開いていても1回で確定） |
| `Tab` | 薄く表示されたユーザ辞書の予測候補を確定する（表示がないときは変換中なら確定してから通過） |
| `Space`、`↓`、`Control+N` | 候補一覧を開く・次の候補へ |
| `↑`、`Control+P` | 前の候補へ |
| `1`〜`9` | 候補一覧からその番号の候補を選ぶ |
| `←`、`→`、`Control+J`、`Control+K` | 文節を左右に移る |
| `Shift+←`、`Shift+→`、`Control+B`、`Control+F` | 変換する文節を縮める・伸ばす |
| `Backspace`、`Control+H` | 1文字消す |
| `Escape`、`Control+G` | 候補一覧を閉じる・かなに戻す・取り消す |
| `Control+Backspace` | 直前の確定を元に戻す |
| `Control+Shift+R` | 選択範囲の変換ミスをチェックする（モデル導入時） |

### 使い方のヒント

- **かな入力で1文字だけ英数字を打つ**: 1キーだけ打って `Space` を押すと、そのキーの英字や数字が先頭に出ます（例: `か` のキーなら `t`）。
- **US キーボード＋Karabiner-Elements でかな入力する**: US 配列を JIS 配列として使っているときは、**設定…** の **かな入力の英数キー** を **US 配列** にしてください。記号の候補がキーの刻印と合います。
- **設定のカスタマイズ**: ライブ変換の切り替え、キー割り当て（**設定… → キー**）、句読点、英語のあとの空白、文脈として読む文字数などは **設定…** から変えられます。細かな動作は [docs/typing.md](docs/typing.md)、全設定項目は [docs/settings.md](docs/settings.md) を参照してください。

## 設定ファイル

通常は直接編集する必要はありません。内容はすべてメニューの **設定…** から変更できます。別の Mac へ設定をコピーしたり、ファイルで管理したりしたい場合は `~/Library/Application Support/konbu/settings.json` を編集します。

既定値と異なる項目だけを書けば足ります（省略した項目は既定値が使われます）。

```json
{
  "context_range": 120,
  "predict": false,
  "space_after_english": false,
  "keys": {
    "range_check": ["ctrl+opt+r"]
  }
}
```

手で書き換えた設定は、次に Konbu が有効になったときに反映されます（一度ほかの入力ソースに切り替えてから Konbu に戻します）。すべての項目と指定できる値は [docs/settings.md](docs/settings.md) を参照してください。

## ユーザ辞書ファイル（`dictionary.toml`）

macOS のユーザ辞書に加えて、`~/.config/konbu/dictionary.toml` に書いた語も予測や変換候補として使えます（dotfiles 管理用のシンボリックリンクも読み込めます）。

端末から語を追加できます。起動中の Konbu にすぐ反映されます。

```sh
konbu dict add よろ よろしくお願いいたします。
```

Konbu がこのファイルを書き換えるのは、このコマンドを実行したときだけです。コメントやほかの項目はそのまま残ります。手で編集した内容は、次に Konbu が有効になったときに反映されます。

```toml
[words]
"よろ" = "よろしくお願いいたします。"
"じゅうしょ" = ["東京都...", "大阪府..."]
```

同じ読みに複数の登録がある場合は `dictionary.toml` の項目が先に並び、続いて macOS ユーザ辞書の項目が重複なしで並びます。詳しい仕様とエラー時の扱いは [docs/settings.md](docs/settings.md) を参照してください。

## 言語モデル

アプリ本体にモデルは含まれません。選んだモデルを `konbu setup`、初回利用時の自動ダウンロード、または設定画面の **モデル** タブから Hugging Face より取得し、手元の Mac 上で専用形式に変換して使います。取得するのは固定 URL のモデルファイルのみで、サイズと SHA-256 を検証します。

| モデル | 特徴 | ダウンロード / 変換後 | ライセンス |
|---|---|---|---|
| [genmai-90M](https://huggingface.co/subdiox/genmai-90M)（初期設定） | 標準モデル | 約 362 MB / 約 76 MB | CC BY-SA 4.0 |
| [genmai-310M](https://huggingface.co/subdiox/genmai-310M)（任意） | メモリを多く使うが、精度を優先するモデル | 約 336 MB / 約 336 MB | CC BY-SA 4.0 |

変換後に不要になった元ファイルは、**設定… → モデル → 未使用ファイルを整理…** から対象を確認したうえで削除できます。モデルの出典や変換内容の詳細は [licenses/MODELS.md](licenses/MODELS.md)、別のモデルに対応させる方法は [docs/adapters.md](docs/adapters.md) にあります。

## ファイルの場所

Konbu が配置・保存するファイルは次のとおりです。

| 内容 | 場所 | サイズ | `brew upgrade` | `brew uninstall` | `brew uninstall --zap` |
|---|---|---|---|---|---|
| アプリ本体 | `~/Library/Input Methods/Konbu.app` | 約 28 MB | 置き換わる | 削除 | 削除 |
| 内蔵辞書（アプリ同梱・ダウンロード不要・Mozc データから生成・編集不可） | `Konbu.app/Contents/Resources/konbu.dict` | 約 22 MB（本体に含む） | 置き換わる | 削除 | 削除 |
| ライセンス表記 | `Konbu.app/Contents/Resources/licenses/` | 約 31 KB（本体に含む） | 置き換わる | 削除 | 削除 |
| 設定ファイル | `~/Library/Application Support/konbu/settings.json` | 1 KB 未満 | 残る | 残る | 削除 |
| ユーザ辞書ファイル（任意。手で作るか `konbu dict add` で作成） | `~/.config/konbu/dictionary.toml` | 任意（上限 1 MiB） | 残る | 残る | 残る |
| よく選ぶ変換の記録と鍵 | `~/Library/Application Support/konbu/choices.bin`、`choices.key` | 最大 24.6 KB＋16 B（権限 `0600`） | 残る | 残る | 削除 |
| 言語モデル | `~/Library/Application Support/konbu/models/<モデル名>/` | `genmai-90M`: 約 76 MB（元ファイル 約 362 MB）／`genmai-310M`: 約 336 MB（元ファイル 約 336 MB） | 残る | 残る | 削除 |

`~/Library/Application Support/konbu/models/<モデル名>/` の中では、変換に実際に使うファイルは `konbu.weights` のみで、`source/` にあるダウンロード元ファイル（`model.safetensors` / `model-8bit.safetensors`、`tokenizer.json`、`config.json`、`tokenizer_config.json`）は変換後に **設定… → モデル → 未使用ファイルを整理…** から削除できます。

- **Finder で開く**: ターミナルで `open "$HOME/Library/Application Support/konbu"` を実行すると、設定とモデルのフォルダを Finder で開けます（設定を保存するかモデルをダウンロードすると作成されます）。
- **別の Mac へ移す**: Konbu をインストールした別の Apple シリコン Mac に、`~/Library/Application Support/konbu/`（`settings.json` と各モデルの `konbu.weights`、またはフォルダごと）を同じ場所へコピーすればそのまま引き継げます。
- **入力テキストの保存**: Konbu は入力した文章や変換履歴をディスクに保存せず、周囲の文脈や直前の確定もメモリ上だけで一時保持します（フォーカス移動や 60 秒経過で消去）。よく選ぶ変換の記録（`choices.bin`、`choices.key`、いずれも権限 `0600`）は手動で選んだ単語だけを端末固有の鍵で 64 ビット指紋化して保持し、元の単語や文章・文脈・時刻は一切残しません。既存の `predict_learning.bin` がある場合は変更も削除もしません。
- **ログやキャッシュなど**: Konbu 自身が `~/Library/Logs`、`~/Library/Caches`、`~/Library/Preferences` などに別のファイルを作ることはありません（モデル取得中だけ `models/<モデル名>/` 内に一時ディレクトリ `.staging-*` を作り、完了時に削除します）。

## 更新とアンインストール

更新は次のコマンドで行います。

```sh
brew upgrade --cask konbu
```

アンインストールする前に、**システム設定 → キーボード → テキスト入力 → 入力ソース → 編集…** から Konbu を外してください。

```sh
brew uninstall --cask konbu         # アプリ本体のみ削除（設定とモデルは残る）
brew uninstall --zap --cask konbu   # 設定とダウンロード済みモデルも削除
```

## 開発とドキュメント

変換エンジン、Metal / CPU 推論、InputMethodKit 連携は [Odin](https://odin-lang.org/) で書かれています。画面には [gekko](https://github.com/tacogips/gekko)（`vendor/gekko`）を使い、辞書は [Mozc](https://github.com/google/mozc) の公開データから生成しています。中核のアルゴリズムと状態遷移は Lean 4 と Quint で形式検証しています。

- [docs/development.md](docs/development.md) — ビルド、テスト、形式検証の手順
- [docs/install.md](docs/install.md) — 手元でビルドしたアプリの入れ方とリリース手順
- [docs/typing.md](docs/typing.md) — ライブ変換、英数字・記号、かっこ、文節編集の仕様
- [docs/predict.md](docs/predict.md) — ユーザ辞書からの即時予測、薄い文字のオーバーレイ表示、英単語の分かち書き変換
- [docs/learning.md](docs/learning.md) — よく選ぶ変換の優先ルール、しきい値の測定、記録形式とプライバシー
- [docs/settings.md](docs/settings.md) — `settings.json` とキー割り当ての全項目
- [docs/adapters.md](docs/adapters.md) — モデルアダプターの契約と追加方法
- [docs/requirements-status.md](docs/requirements-status.md) — 要件ごとの自動検証・手動確認の状況
- [docs/manual-check.md](docs/manual-check.md) — 実機での手動確認チェックリスト
- [design-docs/requirements.md](design-docs/requirements.md) — 要件定義
- [design-docs/design.md](design-docs/design.md) — 詳細設計
- [design-docs/measurements.md](design-docs/measurements.md) — 変換精度、応答時間、メモリの測定結果

## ライセンス

Konbu のソースコードは [MIT License](LICENSE) です。同梱する辞書データ（Mozc 由来: BSD-3-Clause、IPAdic、ICOT、沖縄辞書）および利用者がダウンロードする言語モデル（CC BY-SA 4.0）には、それぞれ別のライセンスが適用されます。詳細は [licenses/README.md](licenses/README.md) と [licenses/MODELS.md](licenses/MODELS.md) をご覧ください。
