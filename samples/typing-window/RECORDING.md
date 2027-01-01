# 録画のしかた

Konbu の動画を撮り直すときの手順です。前回の動画（`docs/media/konbu-promo.mp4`、約30秒）で使ったプロンプトと数値も残してあります。

## 1. 何を見せるか

| 台本 | 見せること | 注目してほしいところ |
|---|---|---|
| `clip-live` | 打つだけで変換される | 変換キーを一度も押さない |
| `clip-across` | 文全体を見て、いくつもの単語をまとめて変換する | 「橋で」が「箸でご飯を食べる」、「機会を」が「機械を修理する」、「生家の」が「成果の効果が上がる」に変わる瞬間 |
| `clip-context` | 同じ読みを前後の言葉で書き分ける | 手紙を**書く**、油絵を**描く**、野菜を**切る**、コートを**着る** |
| `clip-mixed` | 日本語と英語を切り替えずに打つ | かな入力のまま `laptop` が英語になる |
| `clip-brackets` | 開いたかっこに合う閉じかっこが先頭に出る | 候補の1番目 |
| `clip-check` | 書いた文章の誤変換をまとめて見つけて直す | 離れた2か所（機械、厚い）が一度に見つかる |

`clip-across` では、最初の言葉のあとに約1秒待ちます。**一度まちがった漢字が見えてから直る**のが要点なので、この間は切らないでください。

## 2. 画面を録画する

1. 撮りたい版の Konbu を入れ、入力ソースに追加します。
2. 台本を作り、先に録画なしで試します。記録（ログ）の文章が期待どおりか確かめます。モデルや辞書が変わると、変換の結果も変わります。
3. 録画します。始まったら、終わるまでキーボードとマウスに触れません。

```sh
samples/typing-window/build.sh
python3 samples/typing-window/steps.py bin/typing-window/steps
cd bin/typing-window
./window steps/clip-across.txt clip-across.log - 60 && cat clip-across.log
for c in live across context mixed brackets check; do
	./window steps/clip-$c.txt clip-$c.log clip-$c.mov 60 || break
done
```

前の版の動画は、見た目と変換結果が変わっていなければ使い回せます。録画なし（`-`）で台本を実行し、記録を比べて確かめます。0.1.6 の動画では `clip-live`、`clip-mixed`、`clip-brackets`（0.1.1）と `clip-check`（0.1.3）を使い回し、`clip-across` だけを撮ります。

元の動画は消さず、版ごとに `~/Movies/Konbu/raw-<版>/` に残します。映すのは試験用ウィンドウだけです。文章は作ったものを使い、デスクトップ、名前、実際に打った文章は映しません。

## 3. 依頼文（プロンプト）

### 録画を Claude に頼むとき

> `samples/typing-window/RECORDING.md` を読み、いま入っている Konbu で録画して。
> 台本は `clip-live`、`clip-across`、`clip-context`、`clip-mixed`、`clip-brackets`、`clip-check`。
> まず録画なしで全部試し、変換が期待と違う台本は知らせて。文章を都合よく差し替えるときは、先に理由を言うこと。
> 録画は `~/Movies/Konbu/raw-<版>/` に置き、Finder で開いて。映すのは試験用ウィンドウだけ。

### マスコットの動き（画像から動画を作るモデル）

前回は Runway で `kling-4-flash`、5秒、720p、音声なし。最初のコマは `promo/frame.py` で作った、無地の背景にアイコンを置いた画像です。

共通の文:

> Soft felted-wool mascot character, exactly as in the image: same shape, same face with two small black bead eyes, thin smile line and pink cheeks, no new features, no arms, mouth never opens. Locked static camera, plain empty cream background stays completely plain, soft even light, gentle stop-motion charm. No text, no letters, no other objects.

始まり（`open.mp4`）、共通の文に続けて:

> It wiggles its wavy kelp body from side to side like seaweed in a slow current, the curled tip on its head swaying a beat later, blinks once, then does one small happy hop on its short feet and lands softly, settling still in the middle.

終わり（`end.mp4`）、共通の文に続けて:

> It leans a little to the left, a little to the right, does two quick joyful little hops, squeezes its eyes shut for a moment in delight, then makes a small polite bow towards the viewer and comes back up, standing still.

### 音楽

前回は `eleven-music-v2.5`、32秒、歌なし（`music.mp3`）。

> Warm, playful, light instrumental for a short product film about a cute kelp mascot: pizzicato strings, marimba, soft ukulele, gentle finger snaps, small bubbly percussion. 104 BPM, major key, starts straight away with a friendly motif, builds slightly at 5 seconds, steady and unobtrusive in the middle, one clear cheerful ending chord at 31 seconds. No vocals.

生成は有料です。始める前に費用を確かめます。アカウントの情報や、アップロード先の URL はここに書きません。

## 4. 編集する

1つのフォルダに `clip-*.mov`、`open.mp4`、`end.mp4`、`music.mp3` を置き、その中で実行します。Python の Pillow と numpy、ffmpeg が必要です。

```sh
python3 <repo>/samples/typing-window/promo/clean.py   # マスコットの背景をそろえる
python3 <repo>/samples/typing-window/promo/cut.py     # promo.mp4 を作る
```

- `cut.py` は、前回の動画の構成と切り出し位置（`seg` の秒数）をそのまま残したものです。**撮り直したら、秒数を新しい録画に合わせて直します。** 2番目の場面は、次の動画から `clip-context` の代わりに `clip-across` を使います。その秒数はまだ前回の `clip-context` のものです。
- 速くした場面には「1.5倍速」、途中を省いた場面には「一部省略」と必ず出します。変換の結果は加工しません。
- 1場面は4〜5秒、全体で約30秒が目安です。`clip-across` は全部で約25秒あるので、「箸」と「機械」の2つの例だけを使い、直る前の漢字が見える部分を残します。
- README 用の GIF は、できた動画から 3 MB 以下になるように作ります。
