import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { AnimationFrameScheduler } from 'nitro-ui-core'
import { isLiquidGlassSupported, LiquidGlassView } from 'nitro-ui-glass'
import { TapGestureRecognizer, Text, useSafeAreaInsets, View } from 'nitro-ui-renderer'
import { RubiksCubeView } from 'app-rubikscube'
import { Slider } from './Slider'

/** Metal 側のクリアカラー（RubiksCubeRenderer.clearColor）と一致させる背景色。 */
const BACKGROUND = 0x101418ff
const SURFACE = 0x1f2429ff
const ACCENT = 0xff9f45ff
const CUBE_SIZE = 320

type Stats = { fps: number; gpuMs: number; jsFps: number }

/**
 * JS スレッド（= iOS ではメインスレッド）が 1 秒間に何回 requestAnimationFrame を処理できたか。
 * 描画 FPS が高くてもこれが落ちていれば、UI 操作の応答が悪くなっている。
 */
function useJsFrameRate(onSecond: (jsFps: number) => void) {
  const callback = useRef(onSecond)
  callback.current = onSecond
  useEffect(() => {
    const scheduler = new AnimationFrameScheduler()
    let frames = 0
    let windowStart = -1
    let id = 0
    const tick = (timestamp: number) => {
      if (windowStart < 0) windowStart = timestamp
      frames++
      const elapsed = timestamp - windowStart
      if (elapsed >= 1000) {
        callback.current((frames * 1000) / elapsed)
        frames = 0
        windowStart = timestamp
      }
      id = scheduler.requestAnimationFrame(tick)
    }
    id = scheduler.requestAnimationFrame(tick)
    return () => {
      scheduler.cancelAnimationFrame(id)
      scheduler.dispose()
    }
  }, [])
}

function useTap(onTap: () => void) {
  const latest = useRef(onTap)
  latest.current = onTap
  const gestures = useMemo(() => {
    const gesture = new TapGestureRecognizer()
    gesture.onTap = () => latest.current()
    return [gesture]
  }, [])
  useEffect(() => () => gestures.forEach((g) => g.dispose()), [gestures])
  return gestures
}

export function App() {
  const insets = useSafeAreaInsets()
  const [speed, setSpeed] = useState(1.0)
  const [paused, setPaused] = useState(false)
  const [stats, setStats] = useState<Stats>({ fps: 0, gpuMs: 0, jsFps: 0 })

  // ネイティブの描画ループから約 1 秒ごとに届く
  const onStats = useCallback((fps: number, gpuMs: number) => {
    setStats((s) => ({ ...s, fps, gpuMs }))
  }, [])
  useJsFrameRate((jsFps) => setStats((s) => ({ ...s, jsFps })))

  const togglePause = useTap(() => {
    setPaused((p) => {
      // 停止中は描画ループごと止まり onStats が来ないので、表示を 0 にしておく
      if (!p) setStats((s) => ({ ...s, fps: 0, gpuMs: 0 }))
      return !p
    })
  })

  return (
    <View
      layout={{ flex: 1, paddingTop: insets.top, paddingBottom: insets.bottom }}
      style={{ background: BACKGROUND }}
    >
      <Text
        fontSize={17}
        fontWeight="semibold"
        color="white"
        textAlign="center"
        layout={{ paddingVertical: 14 }}
      >
        Metal × NitroUI Rubik's Cube
      </Text>

      <View layout={{ flex: 1, justifyContent: 'center', alignItems: 'center' }}>
        <RubiksCubeView
          speed={speed}
          paused={paused}
          onStats={onStats}
          layout={{ width: CUBE_SIZE, height: CUBE_SIZE }}
        />
      </View>

      <View
        layout={{ marginHorizontal: 16, marginBottom: 16, paddingTop: 16, paddingBottom: 20, paddingHorizontal: 20 }}
        style={{ background: SURFACE, cornerRadius: 24 }}
      >
        <View layout={{ flexDirection: 'row', justifyContent: 'space-between', marginBottom: 12 }}>
          <Stat label="描画 FPS" value={stats.fps.toFixed(0)} />
          <Stat label="GPU ms" value={stats.gpuMs.toFixed(2)} />
          <Stat label="JS rAF/s" value={stats.jsFps.toFixed(0)} />
        </View>

        <View layout={{ flexDirection: 'row', alignItems: 'center' }}>
          <Text fontSize={17} fontWeight="medium" color="white" layout={{ flex: 1 }}>回転スピード</Text>
          <Text fontSize={17} fontWeight="medium" color="white">{`×${speed.toFixed(1)}`}</Text>
        </View>

        <Slider value={speed} min={0} max={5} step={0.1} onChange={setSpeed} />

        <LiquidGlassView
          interactive
          tintColor={ACCENT}
          style={{ cornerRadius: 24, background: isLiquidGlassSupported ? undefined : ACCENT }}
          layout={{ marginTop: 8, height: 48, justifyContent: 'center', alignItems: 'center' }}
          gestureRecognizers={togglePause}
        >
          <Text fontSize={17} fontWeight="semibold" color="black">{paused ? '▶︎ 再開' : '❚❚ 一時停止'}</Text>
        </LiquidGlassView>
      </View>
    </View>
  )
}

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <View layout={{ alignItems: 'center', flex: 1 }}>
      <Text fontSize={22} fontWeight="bold" color={ACCENT}>{value}</Text>
      <Text fontSize={12} color={0x9aa3adff}>{label}</Text>
    </View>
  )
}
