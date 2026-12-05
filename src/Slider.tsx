import { useEffect, useMemo, useRef } from 'react'
import { GestureRecognizerState, PanGestureRecognizer, View } from 'nitro-ui-renderer'

export interface SliderProps {
  value: number
  min: number
  max: number
  /** 値の刻み（0 以下で連続値）。 */
  step?: number
  enabled?: boolean
  onChange: (value: number) => void
}

const THUMB = 28
const TRACK_HEIGHT = 6
const ACTIVE = 0xff9f45ff
const INACTIVE = 'rgba(255, 255, 255, 0.18)'

/**
 * NitroUI には Slider コンポーネントが無いので、View + PanGestureRecognizer で組み立てる。
 * つまみ位置は % レイアウトで決めるので、幅の計測は「ドラッグ開始時に 1 回」だけ行う。
 * ジェスチャーのコールバックはメインスレッドで同期的に JS に届く。
 */
export function Slider({ value, min, max, step = 0, enabled = true, onChange }: SliderProps) {
  // コールバックから常に最新の props を読めるように ref に入れる（ジェスチャーは 1 回だけ作る）
  const latest = useRef({ value, min, max, step, onChange })
  latest.current = { value, min, max, step, onChange }

  const pan = useMemo(() => {
    const gesture = new PanGestureRecognizer()
    let startValue = 0
    let trackWidth = 1
    gesture.onPan = (recognizer, view) => {
      const { min, max, step, onChange } = latest.current
      if (recognizer.state === GestureRecognizerState.Began) {
        startValue = latest.current.value
        trackWidth = Math.max(1, view.getFrame().width - THUMB)
      }
      if (recognizer.state !== GestureRecognizerState.Began && recognizer.state !== GestureRecognizerState.Changed) {
        return
      }
      const dx = recognizer.translation(view).x
      let next = startValue + (dx / trackWidth) * (max - min)
      if (step > 0) next = Math.round(next / step) * step
      next = Math.min(max, Math.max(min, next))
      if (next !== latest.current.value) onChange(Number(next.toFixed(6)))
    }
    return gesture
  }, [])
  const gestures = useMemo(() => [pan], [pan])

  useEffect(() => () => pan.dispose(), [pan])
  useEffect(() => { pan.isEnabled = enabled }, [pan, enabled])

  const fraction = max > min ? (value - min) / (max - min) : 0
  const percent: `${number}%` = `${Math.round(fraction * 10000) / 100}%`

  return (
    <View
      gestureRecognizers={gestures}
      layout={{ height: 44, justifyContent: 'center', paddingHorizontal: THUMB / 2 }}
      style={{ opacity: enabled ? 1 : 0.4 }}
    >
      {/* レール（つまみ半径ぶん内側） */}
      <View layout={{ height: TRACK_HEIGHT }} style={{ background: INACTIVE, cornerRadius: TRACK_HEIGHT / 2 }}>
        <View layout={{ height: TRACK_HEIGHT, width: percent }} style={{ background: ACTIVE, cornerRadius: TRACK_HEIGHT / 2 }} />
        <View
          layout={{ position: 'absolute', left: percent, top: (TRACK_HEIGHT - THUMB) / 2, width: THUMB, height: THUMB, marginLeft: -THUMB / 2 }}
          style={{ background: 'white', cornerRadius: THUMB / 2 }}
        />
      </View>
    </View>
  )
}
