//
//  HybridNativeRubiksCubeView.swift
//
//  JS（React）から生成・更新されるネイティブビュー。
//  NitroUI の JS はメインスレッドで動くため、prop の setter はメインスレッドで同期的に呼ばれる。
//  ここでは値を RubiksCubeMetalView に渡すだけにして、重い処理はしない。
//

internal import NitroModules
internal import NitroUIRenderer
internal import UIKit

final class HybridNativeRubiksCubeView: HybridNativeRubiksCubeViewSpec {
  typealias AllowedChildrenType = Never  // 子ビューなし

  let view = RubiksCubeMetalView(frame: .zero)
  let layoutNode = LayoutNode()
  var parentReference: (any HybridViewSpec)?
  var gestureRecognizers: [any HybridGestureRecognizerSpec] = []

  var speed: Double = 1.0 {
    didSet { view.speed = Float(max(0, speed)) }
  }

  var paused = false {
    didSet { view.isPaused = paused }
  }

  var onStats: (any Callback<(Double, Double), Void>)? {
    didSet {
      guard let onStats else {
        view.statsHandler = nil
        return
      }
      view.statsHandler = { fps, gpuMs in
        try? onStats.callSync(fps, gpuMs)
      }
    }
  }
}
