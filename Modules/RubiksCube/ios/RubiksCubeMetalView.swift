//
//  RubiksCubeMetalView.swift
//
//  CAMetalLayer をバッキングに持つ UIView。描画ループ（CADisplayLink）はこのビューが持つ。
//  - ウィンドウに載っている間だけループを回す（画面外・バックグラウンドでは止まる）
//  - JS からの speed / paused はメインスレッドで同期的に届き、値を書き換えるだけ（次フレームから反映）
//

import Metal
import QuartzCore
import UIKit

final class RubiksCubeMetalView: UIView {
  override class var layerClass: AnyClass { CAMetalLayer.self }
  private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

  /// 基準の角速度 [rad/s]（speed = 1.0 のとき）。Flutter 版と同じ値。
  private static let baseAngularVelocityX: Float = 0.55
  private static let baseAngularVelocityY: Float = 0.90

  private let renderer: RubiksCubeRenderer?
  private var displayLink: CADisplayLink?

  // 回転状態（メインスレッドのみで更新）
  private var angleX: Float = 0
  private var angleY: Float = 0
  private var lastTimestamp: CFTimeInterval?

  var speed: Float = 1.0

  var isPaused = false {
    didSet {
      guard isPaused != oldValue else { return }
      if !isPaused { lastTimestamp = nil }  // 停止期間ぶん角度が飛ばないようにリセット
      updateDisplayLink()
    }
  }

  /// 約 1 秒ごとに (fps, 平均 GPU ms) を通知する（メインスレッド）。
  var statsHandler: ((Double, Double) -> Void)?
  private var statsWindowStart: CFTimeInterval = 0
  private var framesInWindow = 0
  private var gpuSecondsInWindow: Double = 0

  override init(frame: CGRect) {
    renderer = RubiksCubeGPU.shared.map(RubiksCubeRenderer.init(gpu:))
    super.init(frame: frame)
    backgroundColor = UIColor(red: 0x10 / 255.0, green: 0x14 / 255.0, blue: 0x18 / 255.0, alpha: 1)
    isOpaque = true
    renderer?.configure(layer: metalLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  deinit {
    displayLink?.invalidate()
  }

  // MARK: - Layout / lifecycle

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if let screen = window?.windowScene?.screen {
      contentScaleFactor = screen.nativeScale
    }
    updateDrawableSize()
    updateDisplayLink()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateDrawableSize()
  }

  private func updateDrawableSize() {
    let scale = contentScaleFactor
    let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    guard size.width > 0, size.height > 0, size != metalLayer.drawableSize else { return }
    metalLayer.drawableSize = size
    renderer?.resize(width: Int(size.width), height: Int(size.height))
    // 一時停止中でもリサイズ後の絵が空にならないよう 1 フレーム描いておく
    renderFrame()
  }

  private func updateDisplayLink() {
    let shouldRun = window != nil && !isPaused && renderer != nil
    if shouldRun, displayLink == nil {
      let link = CADisplayLink(target: DisplayLinkProxy(owner: self), selector: #selector(DisplayLinkProxy.onFrame(_:)))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
      link.add(to: .main, forMode: .common)
      displayLink = link
      statsWindowStart = CACurrentMediaTime()
      framesInWindow = 0
      gpuSecondsInWindow = 0
    } else if !shouldRun, let link = displayLink {
      link.invalidate()
      displayLink = nil
      lastTimestamp = nil
    }
  }

  // MARK: - Render loop

  fileprivate func onDisplayLink(_ link: CADisplayLink) {
    let now = link.timestamp
    let dt = lastTimestamp.map { Float(min(now - $0, 0.1)) } ?? 0  // 長いフレーム落ちでも飛びすぎない
    lastTimestamp = now

    angleX = (angleX + Self.baseAngularVelocityX * speed * dt).truncatingRemainder(dividingBy: 2 * .pi)
    angleY = (angleY + Self.baseAngularVelocityY * speed * dt).truncatingRemainder(dividingBy: 2 * .pi)
    renderFrame()

    let elapsed = now - statsWindowStart
    if elapsed >= 1.0 {
      let fps = Double(framesInWindow) / elapsed
      let gpuMs = framesInWindow > 0 ? gpuSecondsInWindow / Double(framesInWindow) * 1000 : 0
      statsWindowStart = now
      framesInWindow = 0
      gpuSecondsInWindow = 0
      statsHandler?(fps, gpuMs)
    }
  }

  private func renderFrame() {
    guard let renderer, window != nil else { return }
    renderer.render(layer: metalLayer, angleX: angleX, angleY: angleY) { [weak self] gpuSeconds in
      // GPU 完了ハンドラ（Metal の内部スレッド）→ 集計はメインスレッドで
      DispatchQueue.main.async {
        guard let self else { return }
        self.framesInWindow += 1
        self.gpuSecondsInWindow += gpuSeconds
      }
    }
  }
}

/// CADisplayLink はターゲットを強参照するため、循環参照を避ける弱参照プロキシ。
private final class DisplayLinkProxy: NSObject {
  weak var owner: RubiksCubeMetalView?

  init(owner: RubiksCubeMetalView) {
    self.owner = owner
  }

  @objc func onFrame(_ link: CADisplayLink) {
    guard let owner else {
      link.invalidate()
      return
    }
    owner.onDisplayLink(link)
  }
}
