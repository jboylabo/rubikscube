import { iOS } from 'nitro-core'
import type { View } from 'nitro-ui-renderer/hybrids'

export * from '#nitro/NativeRubiksCubeView'

/**
 * Metal でルービックキューブを描画するネイティブビュー（iOS 専用）。
 * 描画ループ（CADisplayLink）はネイティブ側で完結し、JS は速度と一時停止状態を渡すだけ。
 */
@iOS({ language: 'swift', implementation: { className: 'HybridNativeRubiksCubeView' } })
export declare class NativeRubiksCubeView extends View {
  public constructor()
  /** 回転速度の倍率（1.0 = 標準）。 */
  speed: number
  /** true の間は描画ループごと停止する。 */
  paused: boolean
  /** 約 1 秒ごとに描画 FPS と GPU 時間（ms, 平均）を通知する。 */
  onStats: ((fps: number, gpuMs: number) => void) | undefined
}
