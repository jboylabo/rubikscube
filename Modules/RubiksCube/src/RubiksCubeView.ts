import { registerView, viewPropsSetters, type SharedViewProps } from 'nitro-ui-renderer'
import { NativeRubiksCubeView } from './specs/NativeRubiksCubeView.nitro'

export interface RubiksCubeViewProps extends SharedViewProps {
  /** 回転速度の倍率。既定値 1。 */
  speed?: number
  /** 一時停止。既定値 false。 */
  paused?: boolean
  /** 約 1 秒ごとに描画 FPS と平均 GPU 時間（ms）を受け取る。 */
  onStats?: (fps: number, gpuMs: number) => void
}

declare module 'nitro-ui-renderer' {
  interface ViewDefinitionMap {
    RubiksCubeView: { view: NativeRubiksCubeView; props: RubiksCubeViewProps }
  }
}

/** Metal で描画するルービックキューブ。サイズは layout で明示すること。 */
export const RubiksCubeView = registerView('RubiksCubeView', () => new NativeRubiksCubeView(), {
  ...viewPropsSetters,
  speed: (view, speed) => { view.speed = speed ?? 1 },
  paused: (view, paused) => { view.paused = paused ?? false },
  onStats: (view, onStats) => { view.onStats = onStats },
})
