# トータルコーデ

手持ちの服・髪・メイク・カラコン・アクセのトータルコーディネートを支える iPhone アプリ（iOS 17 以上）。
案の正本は母艦の `docs/system-proposal-2026-11-13.md` の「追記 29」。

アプリは「送る・撮る・見る・押す」だけ。考える・絵を作るのは家の PC（LifeLog PC。`off53jub/Applewatch` の `pc/`）。
試着の絵は、家の PC の Claude Code が Chrome で Gemini の画面を動かして作る（1 枚 約 2 分）。

## 最初の版（0.1）の画面

- **クローゼット**: 家の PC の服の帳簿（`GET /style/wardrobe`）を種類ごとに一覧。「たぶん」の印は「たぶんある」。「もう無い」は畳んで下に。前に受け取った帳簿は、つながらないときも見られる。
- **試着**: 1 枚目＝自分の写真、2 枚目から＝服や理想の写真（3 枚まで。カメラかライブラリ）→ 種類（服を着た全身／髪だけ／メイクだけ）→ 送る → 待つ（4〜5 分。進みを出す）→ できた絵を見る・写真に保存・共有。
  失敗は家の PC の status に合わせて出す: login＝「家の PC の Claude のログインが切れています」・limit＝「今日はもう作れません」・failed／timeout＝「今は作れませんでした」。
- **設定**: 家の PC のアドレスと鍵。LifeLog アプリと同じやり方（下）。

### おすすめ（K-TC3。家の PC の `/hello` の features に `"style-recs"` があるときだけ）

- 「おすすめ」タブ（いちばん左）。上で「かっこいい／かわいい」を切り替える（taste: cool／cute）。案ごとに題・わけ・合わせる手持ち（写真の小さいタイル）・商品のカード。
- 商品のカード: 「試着する」（合わせる手持ちを先頭から 2 つまで・外せる → `POST /style/tryon` に `use_me=1`・`rec_image`・`wardrobe_id` → 試着タブの待ち画面へ）・「お店で見る」（Safari）・いい／いらない（`POST /style/recs/judge`）。
- 右上の「作り直す」（かっこいい系・かわいい系・両方）→ `POST /style/recs/refresh`。作っているあいだは「おすすめを作っています（数十分かかることがあります）」と出し、30 秒おきに見る（最長 90 分。前の案は見られる）。none・failed は say を出す。
- 設定の「自分の写真」（`GET /style/me` で有無・`POST /style/me` で入れ替え）。試着の 1 枚目は「設定の自分の写真を使う」が初め。
- `"style-recs"` が無い家の PC では「家の PC が対応していません」。

### 服の写真（K-TC2。家の PC の `/hello` の features に `"style-photo"` があるときだけ）

- クローゼットを写真のタイル（iPhone で 3 列）にする。写真の無い物は品名のカード。お店の写真でまだ確かめていない物（photo.sure=maybe）には「？」の印。
- 品を開くと、写真・お店のページ・「これで合っていますか」（合っている／違う）・「撮って足す」（カメラかライブラリ）。
- 試着の 2 枚目からに「クローゼットから選ぶ」（写真のある物だけ）。
- 写真は一度取ったら端末にしまう（品ごと。帳簿の photo の file・src・sure のどれかが変わったら取り直す。file はいつも "<id>.jpg" なので file だけでは見ない。写真を足したあとは必ず取り直す）。
- `"style-photo"` が無い家の PC では、今までどおり文字の一覧。

## 家の PC へのつなぎ方（LifeLog と同じ）

- アドレス: LifeLog の設定の「家の PC」の宛先と同じ（Tailscale の `〜.ts.net` か `100.…`、家の中なら `192.168.…`）。ポートを書かなければ 47615。http で送る（Tailscale は通り道が暗号化されている。ATS は `ts.net` とローカルの番号だけ http を許す）。
- 鍵: LifeLog の「合言葉」（オーナーの Bearer の鍵）と同じもの。iPhone のキーチェーンにだけしまう（この端末だけ）。
- 写真は送るボタンを押したときだけ送る。写真・鍵はログにもリポジトリにも入れない。

## 家の PC との約束（K-TC）

どれもオーナーの Bearer の鍵。

| 口 | 中身 |
|---|---|
| `GET /hello` | つながるかの確かめ（LifeLog と同じ）。features に `"style"` があれば K-TC に対応 |
| `GET /style/wardrobe` | 404 `{"error"}` は帳簿がまだ無い。200 は母艦の `private/style/wardrobe.json` そのまま（`{"version","generated_at","counts","empty","items":[{"id","cat","name","color","size","note","sure"}]}`） |
| `POST /style/tryon` | multipart: `kind`＝outfit\|hair\|makeup、`ask`＝任意の文（空なら送らない・500 字まで）、`photo` を順に 1〜4 枚（1 枚目が今の自分。JPEG だけ・1 枚 15MB まで。アプリは長い辺 2048px に縮める）→ `{"id","status":"queued"}`／400・413・503 `{"error"}` |
| `GET /style/tryon/<id>` | `{"id","status":"queued\|running\|ok\|login\|limit\|timeout\|failed\|bad","say","images":["<id>-1.jpg"]}`。404 は知らない id。アプリは 15 秒おきに見る。順番待ち（queued）は送ってから 30 分・作り始め（running）から 12 分であきらめるが、id は覚えておき「もう一度見る」で続きを取れる（家の PC は作り続ける）。失敗のときは say をそのまま出す |
| `GET /style/tryon/<id>/image/<n>` | JPEG（n は 1 から） |
| `GET /style/wardrobe` の各 item の `photo` | `null` か `{"file","src":"shop\|own","sure":"maybe\|yes","page"}`（K-TC2） |
| `GET /style/photo/<id>` | 品の写真（JPEG。K-TC2） |
| `POST /style/photo/<id>/judge` | `{"ok":true\|false}`（お店の写真が合っているか。K-TC2） |
| `POST /style/photo/<id>` | multipart の `photo` 1 枚（撮って足す。K-TC2） |
| `GET /style/recs` | `{"generated_at","state":"ready\|running\|failed\|none","say","running_since","ideas":[{"id","taste":"cool\|cute","title","why","pairs_with":[item id…],"search","price":[下,上],"products":[{"id","name","shop","price","page","image":"<file>" か "","fit_note"}]}]}`。無いときは `{"state":"none"}`（K-TC3。アプリは読めない所を飛ばして読む） |
| `GET /style/recs/image/<file>` | 商品の写真（JPEG。K-TC3） |
| `POST /style/recs/judge` | `{"idea_id","product_id","ok":true\|false}`（K-TC3） |
| `POST /style/recs/refresh` | `{"taste":"cool\|cute\|both"}`（K-TC3） |
| `GET /style/me`・`POST /style/me` | `{"exists":true\|false}`（写真そのものは返さない）・multipart の `photo` 1 枚（自分の写真。K-TC3） |
| `POST /style/tryon` の足し | `use_me=1`・`rec_image=<file>`・`wardrobe_id`（繰り返し可）。並びは 自分 → photo → 商品 → 手持ち で合わせて 1〜4 枚。写真の無い手持ちは 400（アプリは写真のある手持ちだけ選ばせる。K-TC3） |

## 組み立てと配信

`main` に push するか、Actions の「TestFlight」を手で動かす。GitHub Actions の macOS で XcodeGen → アーカイブ → 署名 → TestFlight。
Apple の受け付け結果は ubuntu で待ち、内部テストのグループに渡す。結果は実行のまとめに `TESTFLIGHT_RESULT: …` の 1 行で出る。
リポジトリは非公開なので、macOS の実行時間は GitHub の無料枠（月 2,000 分・macOS は 10 倍で数える）を使う。PR・文書だけの変更では動かさない。

### 最初の準備（一度だけ）

1. App Store Connect: バンドル ID `com.off53jub.totalcoord`・アプリ「トータルコーデ」・内部テストのグループ。
2. GitHub の Secrets（Settings → Secrets and variables → Actions）。値は LifeLog（Applewatch）と同じチームのもの:

| 名前 | 中身 |
|---|---|
| `APPLE_TEAM_ID` | チーム ID |
| `ASC_KEY_ID` | App Store Connect の API キー ID |
| `ASC_ISSUER_ID` | Issuer ID |
| `ASC_KEY_P8` | `.p8` ファイルの中身そのまま |

ファイルから入れる（値を画面やチャットに出さない）:

```powershell
cmd /c "gh secret set ASC_KEY_P8 --repo off53jub/TotalCoord < ""<AuthKey_XXXX.p8 の場所>"""
```

PowerShell 5.1 のパイプ（`Get-Content -Raw ... | gh secret set`）で入れると、文字が足されて鍵として読めなくなった（2026-11-28。CI の警告「ASC_KEY_P8 が鍵として読めません（201 文字）」）。ファイルからそのまま渡す。

## アイコン

`python .github/scripts/make_icon.py`（Pillow が要る）。
