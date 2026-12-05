# e2e でスライダーとボタンが操作できなかった原因の調査

調査日: 2026-12-05 / NitroUI 0.3.0 / e2e 0.26.1 / @e2e-dev/mobile 0.13.1 (agent-device 0.21.45) / iPhone 18 Pro シミュレータ (iOS 27.0)

## 結論

**タッチ入力はアプリに届いている。ブリッジ（JS ↔ ネイティブ）は原因ではない。**
操作できないように見えたのは、iOS のアクセシビリティツリーにボタンやスライダーとして載っていないからだった。
そのため e2e がロケーターで操作対象を見つけられない。

## 確認したこと

### 1. アクセシビリティツリー（agent-device snapshot）

```
@e1 [application] "rubikscube"
  @e2  [text] "Metal × NitroUI Rubik's Cube"
  @e3  [text] "13"          ← 描画 FPS
  ...
  @e9  [text] "回転スピード"
  @e10 [text] "×1.0"
  @e11 [text] "❚❚ 一時停止"
```

- ツリーに出てくるのは `UILabel`（NitroUIRenderer.LabelView）の 11 ノードだけだった。
- **一時停止ボタン**は `button` ではなく、中のラベルの `[text]` として見えるだけ。
  `getByRole('button', ...)` や「ボタンを押して」という agent の指示では見つからない。
- **スライダー**はツリーにまったく出ない。`View` と `PanGestureRecognizer` で組み立てた自作部品なので、`UISlider`（adjustable）としての情報がない。
- Metal のキューブ（`RubiksCubeMetalView`）もツリーには出ない。

### 2. 座標で操作すると動く

| 操作 | 結果 |
| --- | --- |
| `press @e11`（ラベルの中心をタップ） | 「❚❚ 一時停止」が「▶︎ 再開」に変わり、FPS が 0 になった |
| `swipe 110 726 260 726`（つまみを右へ） | 「×1.0」が「×3.2」になった |

つまり UIKit のタッチイベントは NitroUI の `TapGestureRecognizer` と `PanGestureRecognizer` にちゃんと届いている。
その後 JS（React の state）が更新され、さらにネイティブの prop（`speed` / `paused`）にも反映されている。

### 3. 根本原因

- NitroUI 0.3.0 の `View` / `LiquidGlassView` には、`accessibilityRole`、`accessibilityLabel`、`testID`（accessibilityIdentifier）にあたる prop がない。
  renderer の Swift ソースで accessibility を触っているのは `TextInput` と `SplashScreen` だけで、npm にもこれより新しい版はない。
- XCUITest 系のツール（agent-device、Appium、Maestro など）はアクセシビリティツリーを読んで要素を探す。
  そのため、ツリーに意味（role）がない部品は「見えない」「押せない」ことになる。

### 4. Flutter で同じ問題が起きた理由（推測・未検証）

Flutter は全体を 1 枚の描画面に描くので、iOS に見せる要素は Semantics ツリーから作られる。
`GestureDetector` などで自作したボタンやスライダーは、`Semantics(button: true / slider: true, identifier: ...)` を付けないと同じように「ラベルしかない」状態になる。
原因はブリッジではなく「ネイティブのアクセシビリティ要素がない」という同じ構造だと考えられる。

### 5. 副次的な発見

`snapshot` でツリーを取得している間、**描画 FPS が 13、JS rAF/s が 11 まで落ちた**（普段はどちらも 60）。
XCTest がツリーを問い合わせるとメインスレッドを使う。NitroUI では JS も CADisplayLink もメインスレッドで動くので、両方が止まる。
テスト中の FPS の数値は性能の指標として使えない。

## テストでの対処（tests/controls.e2e.ts）

- ボタン: `screen.getByText('❚❚ 一時停止').tap()`。ラベルを押すと親の LiquidGlassView のジェスチャーが反応する。
- スライダー: 「回転スピード」と「×1.0」のラベルの `boundingBox()` から位置を計算し、`screen.swipe({ from, to, duration })` でドラッグする。
  パン認識のあそびでずれる分を吸収するため、端より先まで引っ張って最大値（×5.0）と最小値（×0.0）を確認している。

## 本来の直し方（今後の候補）

アプリ側でアクセシビリティ情報を出せば、座標計算をやめて `getByRole('button')`、`getByTestId('speed-slider')`、agent.act で素直に操作できる。
VoiceOver にも対応できる。

1. **nitro-ui-renderer にパッチを当てる**（`bun patch nitro-ui-renderer`）。
   `View` に `accessibilityLabel` / `accessibilityRole` / `testID` / `accessibilityValue` を足し、
   `UIView.isAccessibilityElement`、`accessibilityTraits`（`.button` / `.adjustable`）、`accessibilityIdentifier` に流す。
   スライダーには `accessibilityIncrement/Decrement` も必要。
2. または、スライダーとボタンをアプリ内のネイティブビュー（`Modules/` で `UISlider` / `UIButton` を包む）に置き換える。
3. 1 を選んだ場合は、同じ要望が https://github.com/margelo/nitro-ui/issues にないか確認して報告する。

## Bun での実行

- `bun run test:e2e` を使う。CLI は `node` のシバンで Node.js 上で動く。mobile エンジンは Node.js でしか公式に検証されていない。
- `bun run test:e2e:bun`（`bunx --bun e2e run`）は Bun ランタイムで動かす。今回は 4/4 パスした。ただし e2e のドキュメントでは mobile は「Bun では未検証」とされている。
- dev server（:8081）は e2e.config.ts の `app.command` から自動で起動する。起動済みならそれを使う。
- 注意: `bunx agent-device ...` を直接叩くと、最新版の agent-device が取得される。
  そのデーモンが残ると、e2e が使うバージョン（@e2e-dev/mobile で固定）と衝突して `ENGINE_FAILURE` になる。
  手で叩くときは、@e2e-dev/mobile が固定しているバージョンを `bunx agent-device@0.21.45 ...` のように指定する（`node_modules/.bun/agent-device@*` で確認できる）。衝突したら `bunx agent-device@<そのバージョン> daemon stop` で止める。
