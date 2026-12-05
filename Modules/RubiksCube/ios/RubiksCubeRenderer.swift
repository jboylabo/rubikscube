//
//  RubiksCubeRenderer.swift
//
//  Flutter 版 RubiksCubeRenderer の移植。違いは描画先だけ:
//    Flutter 版: CVPixelBufferPool → CVMetalTextureCache → FlutterTexture（Flutter が再合成）
//    NitroUI 版: CAMetalLayer の drawable に直接描画して present（UIKit ビューそのもの）
//
//  4x MSAA に描画して drawable へ resolve する。ジオメトリ・シェーダー・行列は Flutter 版と同一。
//

import Metal
import QuartzCore
import simd

// MARK: - シェーダーと共有するデータ構造（RubiksCubeShaders.source と一致させる）

/// 単位立方体の頂点（Metal: CubeVertex, stride 48）
struct CubeVertex {
  var position: SIMD3<Float>
  var normal: SIMD3<Float>
  var uv: SIMD2<Float>
  var face: UInt32
}

/// キューブレット 1 個分のインスタンスデータ（Metal: CubeletInstance, stride 112）
struct CubeletInstance {
  var offset: SIMD3<Float>
  var faceColors: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
}

/// フレーム毎の定数（Metal: Uniforms, stride 160）
struct Uniforms {
  var viewProjection: simd_float4x4
  var model: simd_float4x4
  var lightDirection: SIMD3<Float>
  var cubeletScale: Float
}

// MARK: - 共有 GPU リソース（ビューを作り直してもシェーダーを再コンパイルしない）

final class RubiksCubeGPU {
  static let shared: RubiksCubeGPU? = {
    do { return try RubiksCubeGPU() } catch {
      NSLog("[RubiksCube] Metal init failed: \(error)")
      return nil
    }
  }()

  static let pixelFormat: MTLPixelFormat = .bgra8Unorm
  static let depthFormat: MTLPixelFormat = .depth32Float
  static let sampleCount = 4

  let device: MTLDevice
  let commandQueue: MTLCommandQueue
  let pipelineState: MTLRenderPipelineState
  let depthState: MTLDepthStencilState
  let vertexBuffer: MTLBuffer
  let indexBuffer: MTLBuffer
  let indexCount: Int
  let instanceBuffer: MTLBuffer
  let instanceCount: Int

  enum GPUError: Error {
    case noMetalDevice
    case resourceCreationFailed(String)
  }

  private init() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw GPUError.noMetalDevice }
    guard let queue = device.makeCommandQueue() else { throw GPUError.resourceCreationFailed("command queue") }
    self.device = device
    self.commandQueue = queue

    let library = try device.makeLibrary(source: RubiksCubeShaders.source, options: nil)
    guard let vertexFunction = library.makeFunction(name: "cube_vertex"),
          let fragmentFunction = library.makeFunction(name: "cube_fragment") else {
      throw GPUError.resourceCreationFailed("shader functions")
    }
    let pipelineDescriptor = MTLRenderPipelineDescriptor()
    pipelineDescriptor.label = "RubiksCube Pipeline"
    pipelineDescriptor.vertexFunction = vertexFunction
    pipelineDescriptor.fragmentFunction = fragmentFunction
    pipelineDescriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
    pipelineDescriptor.depthAttachmentPixelFormat = Self.depthFormat
    pipelineDescriptor.rasterSampleCount = Self.sampleCount
    pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)

    let depthDescriptor = MTLDepthStencilDescriptor()
    depthDescriptor.depthCompareFunction = .less
    depthDescriptor.isDepthWriteEnabled = true
    guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else {
      throw GPUError.resourceCreationFailed("depth state")
    }
    self.depthState = depthState

    let (vertices, indices) = Self.makeUnitCube()
    let instances = Self.makeCubelets()
    guard let vb = device.makeBuffer(bytes: vertices, length: MemoryLayout<CubeVertex>.stride * vertices.count),
          let ib = device.makeBuffer(bytes: indices, length: MemoryLayout<UInt16>.stride * indices.count),
          let inst = device.makeBuffer(bytes: instances, length: MemoryLayout<CubeletInstance>.stride * instances.count) else {
      throw GPUError.resourceCreationFailed("buffers")
    }
    vertexBuffer = vb
    indexBuffer = ib
    indexCount = indices.count
    instanceBuffer = inst
    instanceCount = instances.count
  }

  /// 面インデックス 0:+X 1:-X 2:+Y 3:-Y 4:+Z 5:-Z の単位立方体（24 頂点 / 36 インデックス）
  private static func makeUnitCube() -> ([CubeVertex], [UInt16]) {
    let faces: [(n: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>)] = [
      (SIMD3( 1, 0, 0), SIMD3( 0, 0, -1), SIMD3(0, 1,  0)),
      (SIMD3(-1, 0, 0), SIMD3( 0, 0,  1), SIMD3(0, 1,  0)),
      (SIMD3( 0, 1, 0), SIMD3( 1, 0,  0), SIMD3(0, 0, -1)),
      (SIMD3( 0,-1, 0), SIMD3( 1, 0,  0), SIMD3(0, 0,  1)),
      (SIMD3( 0, 0, 1), SIMD3( 1, 0,  0), SIMD3(0, 1,  0)),
      (SIMD3( 0, 0,-1), SIMD3(-1, 0,  0), SIMD3(0, 1,  0)),
    ]
    let corners: [SIMD2<Float>] = [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)]

    var vertices: [CubeVertex] = []
    var indices: [UInt16] = []
    for (faceIndex, face) in faces.enumerated() {
      let base = UInt16(vertices.count)
      for c in corners {
        let position = 0.5 * (face.n + c.x * face.u + c.y * face.v)
        vertices.append(CubeVertex(position: position, normal: face.n, uv: c, face: UInt32(faceIndex)))
      }
      indices += [base, base + 1, base + 2, base, base + 2, base + 3]
    }
    return (vertices, indices)
  }

  /// 3×3×3 = 27 個のキューブレット。外側に面している面だけ標準配色のステッカーを持つ。
  private static func makeCubelets() -> [CubeletInstance] {
    let red    = SIMD4<Float>(0.80, 0.06, 0.10, 1)
    let orange = SIMD4<Float>(1.00, 0.45, 0.00, 1)
    let white  = SIMD4<Float>(0.95, 0.95, 0.95, 1)
    let yellow = SIMD4<Float>(1.00, 0.85, 0.00, 1)
    let green  = SIMD4<Float>(0.00, 0.62, 0.30, 1)
    let blue   = SIMD4<Float>(0.00, 0.30, 0.75, 1)
    let inner  = SIMD4<Float>(0.07, 0.07, 0.08, 0)

    var cubelets: [CubeletInstance] = []
    cubelets.reserveCapacity(27)
    for x in -1...1 {
      for y in -1...1 {
        for z in -1...1 {
          cubelets.append(CubeletInstance(
            offset: SIMD3<Float>(Float(x), Float(y), Float(z)),
            faceColors: (
              x ==  1 ? red    : inner,
              x == -1 ? orange : inner,
              y ==  1 ? white  : inner,
              y == -1 ? yellow : inner,
              z ==  1 ? green  : inner,
              z == -1 ? blue   : inner
            )
          ))
        }
      }
    }
    return cubelets
  }
}

// MARK: - ビュー 1 枚ぶんのレンダラ

final class RubiksCubeRenderer {
  /// 背景色（アプリ側の背景 #101418 と一致）
  static let clearColor = MTLClearColor(red: 0x10 / 255.0, green: 0x14 / 255.0, blue: 0x18 / 255.0, alpha: 1.0)

  private let gpu: RubiksCubeGPU
  private var msaaColorTexture: MTLTexture?
  private var msaaDepthTexture: MTLTexture?
  private var width = 0
  private var height = 0

  /// GPU で同時に処理中のフレーム数の上限（メインスレッドをブロックしないよう try-wait で使う）
  private let inFlightSemaphore = DispatchSemaphore(value: 2)

  init(gpu: RubiksCubeGPU) {
    self.gpu = gpu
  }

  func configure(layer: CAMetalLayer) {
    layer.device = gpu.device
    layer.pixelFormat = RubiksCubeGPU.pixelFormat
    layer.framebufferOnly = true
    layer.maximumDrawableCount = 3
    layer.isOpaque = true
  }

  /// drawable サイズに合わせて MSAA ターゲットを作り直す。
  func resize(width: Int, height: Int) {
    guard width > 0, height > 0, width != self.width || height != self.height else { return }
    self.width = width
    self.height = height
    func make(_ format: MTLPixelFormat) -> MTLTexture? {
      let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
      desc.textureType = .type2DMultisample
      desc.sampleCount = RubiksCubeGPU.sampleCount
      desc.usage = .renderTarget
      // memoryless（タイルメモリのみ）は Apple GPU でのみ使える
      desc.storageMode = gpu.device.supportsFamily(.apple1) ? .memoryless : .private
      return gpu.device.makeTexture(descriptor: desc)
    }
    msaaColorTexture = make(RubiksCubeGPU.pixelFormat)
    msaaDepthTexture = make(RubiksCubeGPU.depthFormat)
  }

  /// 1 フレーム描画して present する。GPU が詰まっている場合はスキップして false を返す。
  /// `completion` は GPU 完了時に Metal の内部スレッドで GPU 時間（秒）付きで呼ばれる。
  @discardableResult
  func render(layer: CAMetalLayer, angleX: Float, angleY: Float,
              completion: @escaping (_ gpuSeconds: Double) -> Void) -> Bool {
    guard let msaaColorTexture, let msaaDepthTexture else { return false }
    guard inFlightSemaphore.wait(timeout: .now()) == .success else { return false }

    guard let drawable = layer.nextDrawable(),
          let commandBuffer = gpu.commandQueue.makeCommandBuffer() else {
      inFlightSemaphore.signal()
      return false
    }
    commandBuffer.label = "RubiksCube Frame"

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = msaaColorTexture
    pass.colorAttachments[0].resolveTexture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .multisampleResolve
    pass.colorAttachments[0].clearColor = Self.clearColor
    pass.depthAttachment.texture = msaaDepthTexture
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1.0

    var uniforms = makeUniforms(angleX: angleX, angleY: angleY)

    if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
      encoder.label = "RubiksCube Encoder"
      encoder.setRenderPipelineState(gpu.pipelineState)
      encoder.setDepthStencilState(gpu.depthState)
      encoder.setFrontFacing(.counterClockwise)
      encoder.setCullMode(.back)
      encoder.setVertexBuffer(gpu.vertexBuffer, offset: 0, index: 0)
      encoder.setVertexBuffer(gpu.instanceBuffer, offset: 0, index: 1)
      encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
      encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
      encoder.drawIndexedPrimitives(type: .triangle,
                                    indexCount: gpu.indexCount,
                                    indexType: .uint16,
                                    indexBuffer: gpu.indexBuffer,
                                    indexBufferOffset: 0,
                                    instanceCount: gpu.instanceCount)
      encoder.endEncoding()
    }

    let semaphore = inFlightSemaphore
    commandBuffer.addCompletedHandler { buffer in
      semaphore.signal()
      completion(max(0, buffer.gpuEndTime - buffer.gpuStartTime))
    }
    commandBuffer.present(drawable)
    commandBuffer.commit()
    return true
  }

  private func makeUniforms(angleX: Float, angleY: Float) -> Uniforms {
    let aspect = Float(width) / Float(max(height, 1))
    let projection = float4x4.perspective(fovyRadians: 40 * .pi / 180, aspect: aspect, near: 0.1, far: 100)
    let view = float4x4.translation(0, 0, -9)
    let model = float4x4.rotationY(angleY) * float4x4.rotationX(angleX + 0.45)
    return Uniforms(viewProjection: projection * view,
                    model: model,
                    lightDirection: simd_normalize(SIMD3<Float>(-0.45, 0.75, 0.65)),
                    cubeletScale: 0.94)
  }
}

// MARK: - 行列ユーティリティ（右手系, Metal の NDC z ∈ [0, 1]）

extension float4x4 {
  static func translation(_ x: Float, _ y: Float, _ z: Float) -> float4x4 {
    float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(x, y, z, 1)))
  }

  static func rotationX(_ angle: Float) -> float4x4 {
    let c = cos(angle), s = sin(angle)
    return float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, c, s, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1)))
  }

  static func rotationY(_ angle: Float) -> float4x4 {
    let c = cos(angle), s = sin(angle)
    return float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
  }

  static func perspective(fovyRadians fovy: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
    let ys = 1 / tan(fovy * 0.5)
    let xs = ys / aspect
    let zs = far / (near - far)
    return float4x4(columns: (SIMD4(xs, 0, 0, 0), SIMD4(0, ys, 0, 0), SIMD4(0, 0, zs, -1), SIMD4(0, 0, zs * near, 0)))
  }
}
