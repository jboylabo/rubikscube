import { describe, test } from '@e2e-dev/mobile';
import { expect } from 'e2e';
import type { Screen } from 'e2e';

// NitroUI 0.3.0 の View にはアクセシビリティ用の prop（role / label / testID）が無い。
// そのため iOS のアクセシビリティツリーには UILabel（[text]）しか出てこない。
// - 一時停止ボタン: LiquidGlassView + TapGestureRecognizer。ツリーには「ボタン」ではなく文字として出るので getByText で押す
// - スライダー: View + PanGestureRecognizer。ツリーにまったく出ないので、隣のラベルの位置から座標を計算してドラッグする
// タッチ自体はアプリに届くので、座標で操作すればどちらも動く（docs/e2e-investigation.md 参照）。

const SPEED_LABEL = '回転スピード';
const PAUSE = '❚❚ 一時停止';
const RESUME = '▶︎ 再開';

/** src/Slider.tsx の THUMB（つまみの直径）と行の高さ。 */
const THUMB = 28;
const SLIDER_ROW_HEIGHT = 44;

/**
 * スライダーはツリーに無いので、上の行（「回転スピード」と「×1.0」）の位置から求める。
 * 両方とも行の幅いっぱいに並んでいて、スライダーはそのすぐ下に同じ幅で置かれている。
 */
async function sliderGeometry(screen: Screen) {
  const label = (await screen.getByText(SPEED_LABEL).boundingBox())!;
  const value = (await screen.getByText(/^×\d/).boundingBox())!;
  const left = label.x + THUMB / 2;
  const right = value.x + value.width - THUMB / 2;
  return {
    y: label.y + label.height + SLIDER_ROW_HEIGHT / 2,
    /** スライダーの値（0〜5）に対応するつまみ中心の x 座標。 */
    xFor: (speed: number) => left + (speed / 5) * (right - left),
    left,
    right,
  };
}

describe('回転スピードのスライダー', () => {
  test('つまみを右端までドラッグすると ×5.0 になる', async ({ app, screen }) => {
    await app.open();
    await screen.getByText('×1.0').waitFor();
    const slider = await sliderGeometry(screen);

    // 右端を越えるまで引っ張る（パン認識のあそび分を見込んで行き過ぎさせ、最大値で止まることを使う）
    await screen.swipe({
      from: { x: slider.xFor(1), y: slider.y },
      to: { x: slider.right + THUMB, y: slider.y },
      duration: 600,
    });

    await expect(screen.getByText(/^×\d/)).toHaveText('×5.0');
  });

  test('つまみを左端までドラッグすると ×0.0 になる', async ({ app, screen }) => {
    await app.open();
    await screen.getByText('×1.0').waitFor();
    const slider = await sliderGeometry(screen);

    await screen.swipe({
      from: { x: slider.xFor(1), y: slider.y },
      to: { x: Math.max(1, slider.left - THUMB), y: slider.y },
      duration: 600,
    });

    await expect(screen.getByText(/^×\d/)).toHaveText('×0.0');
  });
});

describe('一時停止ボタン', () => {
  test('タップすると「再開」表示に変わり描画 FPS が 0 になる', async ({ app, screen }) => {
    await app.open();
    await screen.getByText(PAUSE).waitFor();

    await screen.getByText(PAUSE).tap();

    await expect(screen.getByText(RESUME)).toBeVisible();
    await expect(screen.getByText('0.00')).toBeVisible(); // GPU ms は停止時に 0 表示になる
  });

  test('一時停止中にタップすると「一時停止」表示に戻る', async ({ app, screen }) => {
    await app.open();
    await screen.getByText(PAUSE).tap();
    await screen.getByText(RESUME).waitFor();

    await screen.getByText(RESUME).tap();

    await expect(screen.getByText(PAUSE)).toBeVisible();
  });
});
