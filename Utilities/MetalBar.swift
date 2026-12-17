// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import Metal
import MetalKit
import SwiftUI

/// Barra desenhada na GPU: a barra do disco (usado · pode liberar · livre) e as
/// barras de progresso (primeira verificação, limpeza, varredura do Disk X-Ray).
///
/// Um único shader de fragmento desenha o retângulo arredondado (SDF, com
/// antisserrilhado), os segmentos, o brilho que passa sobre o "pode liberar",
/// o fluxo de "limpando" (listras que correm, faíscas e a frente iluminada), o
/// pulso indeterminado e o halo dos temas neon. Os fins dos segmentos se movem
/// na CPU com amortecimento, quadro a quadro, só enquanto há animação: parada,
/// a view pausa o `MTKView` e não gasta GPU.
///
/// Como no `TreemapMetal`, o shader é compilado em tempo de execução a partir
/// de uma string (o SPM não processa `.metal`) — `MetalBarTests` acusa erro de
/// compilação, que senão cairia em silêncio no desenho SwiftUI de reserva.
///
/// Compilar o shader leva algumas centenas de ms: o `AppDelegate` chama
/// `warmUp()` na abertura, fora da thread principal, para o primeiro desenho
/// do popover não travar. (Device, fila e pipeline do Metal podem ser usados
/// de qualquer thread.)
final class MetalBarRenderer: @unchecked Sendable {
    static let shared = MetalBarRenderer()

    /// Compila o shader em segundo plano.
    static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async { _ = shared }
    }

    /// Mesmo layout (só `float4`) do `BarUniforms` do shader.
    struct Uniforms {
        var ends = SIMD4<Float>.zero
        var color0 = SIMD4<Float>.zero
        var color1 = SIMD4<Float>.zero
        var color2 = SIMD4<Float>.zero
        var track = SIMD4<Float>.zero
        /// tamanho em pixels (x, y), margem do halo, raio do canto.
        var geometry = SIMD4<Float>.zero
        /// tempo, intensidade do brilho, posição do brilho (0…1), segmento do brilho (-1 nenhum).
        var animation = SIMD4<Float>(0, 0, 0, -1)
        /// fluxo "limpando", halo, vão entre segmentos (px), indeterminado.
        var effects = SIMD4<Float>.zero
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil)
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "barVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "barFragment")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = Self.pixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    func encode(_ uniforms: Uniforms, into encoder: MTLRenderCommandEncoder) {
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    @MainActor func draw(_ uniforms: Uniforms, in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer()
        else { return }
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].loadAction = .clear
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(uniforms, into: encoder)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// Fora da tela, para testes e retratos (`cacheDisplay` não enxerga Metal).
    /// Devolve uma imagem com alfa pré-multiplicado, fundo transparente.
    func image(_ uniforms: Uniforms) -> CGImage? {
        let width = max(1, Int(uniforms.geometry.x)), height = max(1, Int(uniforms.geometry.y))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let target = device.makeTexture(descriptor: descriptor), let buffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(uniforms, into: encoder)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                           | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct BarUniforms {
        float4 ends;
        float4 color0;
        float4 color1;
        float4 color2;
        float4 track;
        float4 geometry;
        float4 animation;
        float4 effects;
    };

    struct BarVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex BarVertexOut barVertex(uint vid [[vertex_id]]) {
        float2 corner = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
        BarVertexOut out;
        out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
        out.uv = corner;
        return out;
    }

    static float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    fragment float4 barFragment(BarVertexOut in [[stage_in]], constant BarUniforms &u [[buffer(0)]]) {
        float2 size = u.geometry.xy;
        float pad = u.geometry.z;
        float radius = u.geometry.w;
        float time = u.animation.x;
        float flow = u.effects.x;
        float glow = u.effects.y;
        float gap = u.effects.z;
        float indeterminate = u.effects.w;

        float2 inner = max(size - 2.0 * pad, float2(1.0));
        float2 local = in.uv * size - pad;
        float r = min(radius, inner.y * 0.5);
        float2 q = abs(local - inner * 0.5) - (inner * 0.5 - r);
        float dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
        float x = clamp(local.x / inner.x, 0.0, 1.0);

        float e0 = u.ends.x, e1 = u.ends.y, e2 = u.ends.z;
        float filledEnd = max(e0, max(e1, e2));
        int segment = 3;
        float4 color = u.track;
        if (x < e0) { segment = 0; color = u.color0; }
        else if (x < e1) { segment = 1; color = u.color1; }
        else if (x < e2) { segment = 2; color = u.color2; }

        // Vão entre segmentos vizinhos com tamanho (mostra o trilho).
        float gapW = gap / inner.x;
        if (gapW > 0.0) {
            if (segment == 0 && e1 > e0 && x > e0 - gapW) { color = u.track; }
            if (segment == 1 && e2 > e1 && e1 > e0 && x > e1 - gapW) { color = u.track; }
        }
        float4 base = segment < 3 ? color : float4(0.0);

        // Pulso indeterminado: uma luz que atravessa o trilho.
        if (indeterminate > 0.0) {
            float center = fract(time * 0.55) * 1.5 - 0.25;
            float pulse = exp(-pow((x - center) / 0.16, 2.0));
            color = mix(u.track, u.color0, pulse * indeterminate);
            base = u.color0 * pulse;
        }

        // Brilho que passa sobre um segmento (o "pode liberar").
        int sheenSegment = int(u.animation.w);
        if (u.animation.y > 0.0 && segment == sheenSegment) {
            float travel = inner.x + inner.y * 3.0;
            float position = u.animation.z * travel - inner.y * 1.5;
            float t = (local.x - local.y * 0.7) - position;
            float width = max(inner.y * 1.2, 6.0);
            float band = exp(-(t * t) / (2.0 * width * width));
            color.rgb += band * 0.45 * u.animation.y * color.a;
        }

        // "Limpando": listras que correm, faíscas e a frente iluminada.
        if (flow > 0.0 && x < filledEnd) {
            float stripe = sin((local.x - local.y * 1.2 - time * inner.y * 2.6) / max(inner.y, 1.0) * 2.4);
            color.rgb += smoothstep(0.35, 1.0, stripe) * 0.16 * flow * color.a;
            float cell = max(inner.y * 0.55, 2.0);
            float2 grid = float2((local.x + time * inner.y * 1.4) / cell, local.y / cell);
            float2 id = floor(grid);
            float h = hash21(id);
            float twinkle = pow(max(0.0, sin(time * 4.0 + h * 6.2831)), 14.0);
            float2 center = fract(grid) - 0.5;
            float spark = smoothstep(0.32, 0.0, length(center)) * twinkle * step(0.55, h);
            color.rgb += spark * 0.75 * flow * color.a;
            float front = exp(-pow((x - filledEnd) * inner.x / max(inner.y * 1.6, 4.0), 2.0));
            color.rgb += front * 0.5 * flow * color.a;
        }

        float coverage = clamp(0.5 - dist, 0.0, 1.0);
        float4 result = color * coverage;

        // Halo dos temas neon, fora do retângulo, na cor do que está preenchido.
        if (glow > 0.0 && dist > 0.0 && pad > 0.0) {
            // Decai até zero antes da borda da view, para não sair um retângulo.
            float halo = glow * exp(-dist / max(pad * 0.3, 0.5)) * (1.0 - smoothstep(pad * 0.55, pad, dist)) * (1.0 - coverage);
            result += base * halo * 0.7;
        }
        return result;
    }
    """
}

// MARK: - Configuração (o que a barra mostra)

/// O que uma `MetalBar` desenha. Frações de 0 a 1 do comprimento.
struct MetalBarConfiguration: Equatable {
    struct Segment: Equatable {
        var fraction: Double
        var color: Color
    }

    /// Até três segmentos, da esquerda para a direita.
    var segments: [Segment]
    var track: Color
    var cornerRadius: CGFloat = 5
    /// Vão (pt) entre segmentos vizinhos.
    var gap: CGFloat = 0
    /// Índice do segmento que ganha o brilho passageiro (nil: nenhum).
    var sheenSegment: Int?
    /// Efeito "limpando" ativo (listras, faíscas, frente iluminada).
    var flowing = false
    /// Sem valor conhecido: pulso que atravessa o trilho.
    var indeterminate = false
    /// Halo dos temas neon (0 desliga).
    var glow: Double = 0
}

// MARK: - SwiftUI

/// A barra Metal com reserva em SwiftUI (sem Metal, ou se o shader não
/// compilar). Respeita Reduzir Movimento (nada anima, só redesenha quando os
/// valores mudam) e Reduzir Transparência/Aumentar Contraste (sem halo nem
/// brilho).
struct MetalBar: View {
    let configuration: MetalBarConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        var effective = configuration
        if reduceTransparency || contrast == .increased {
            effective.glow = 0
            effective.sheenSegment = nil
        }
        let pad: CGFloat = effective.glow > 0 ? 6 : 0
        return Group {
            if MetalBarRenderer.shared != nil {
                MetalBarRepresentable(configuration: effective, animated: !reduceMotion, pad: pad)
                    .padding(-pad)
            } else {
                FallbackBar(configuration: effective)
            }
        }
        .accessibilityHidden(true)
    }
}

/// O desenho de antes, sem GPU: segmentos lado a lado sobre o trilho.
private struct FallbackBar: View {
    let configuration: MetalBarConfiguration

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: configuration.gap) {
                ForEach(Array(configuration.segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle().fill(segment.color)
                        .frame(width: max(0, proxy.size.width * segment.fraction - configuration.gap))
                }
                Spacer(minLength: 0)
            }
            .background(configuration.track)
            .clipShape(RoundedRectangle(cornerRadius: configuration.cornerRadius))
        }
    }
}

private struct MetalBarRepresentable: NSViewRepresentable {
    let configuration: MetalBarConfiguration
    let animated: Bool
    let pad: CGFloat

    func makeNSView(context: Context) -> MetalBarView {
        let view = MetalBarView()
        update(view, context: context)
        return view
    }

    func updateNSView(_ view: MetalBarView, context: Context) {
        update(view, context: context)
    }

    private func update(_ view: MetalBarView, context: Context) {
        let environment = context.environment
        view.apply(
            configuration: configuration,
            colors: configuration.segments.map { MetalBarView.premultiplied($0.color, in: environment) },
            track: MetalBarView.premultiplied(configuration.track, in: environment),
            animated: animated,
            pad: pad
        )
    }
}

// MARK: - A view Metal

@MainActor
final class MetalBarView: MTKView, MTKViewDelegate {
    private var configuration = MetalBarConfiguration(segments: [], track: .clear)
    private var colors: [SIMD4<Float>] = []
    private var trackColor = SIMD4<Float>.zero
    private var animated = true
    private var pad: CGFloat = 0
    /// Fins (cumulativos) mostrados e os de destino.
    private var shownEnds = SIMD3<Float>.zero
    private var targetEnds = SIMD3<Float>.zero
    private var hasShown = false
    private var lastFrame: CFTimeInterval?
    private let clockStart = CACurrentMediaTime()
    /// O brilho passa duas vezes ao aparecer e quando o valor muda, e para.
    private var sheenStart: CFTimeInterval?
    private static let sheenDuration: CFTimeInterval = 1.6
    private static let sheenPasses = 2.0

    init() {
        super.init(frame: .zero, device: MetalBarRenderer.shared?.device)
        colorPixelFormat = MetalBarRenderer.pixelFormat
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        framebufferOnly = true
        layer?.isOpaque = false
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        delegate = self
        isPaused = true
        enableSetNeedsDisplay = true
        preferredFramesPerSecond = 60
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// Cor do SwiftUI resolvida no ambiente (tema, claro/escuro), em sRGB
    /// com alfa pré-multiplicado, como o shader espera.
    static func premultiplied(_ color: Color, in environment: EnvironmentValues) -> SIMD4<Float> {
        let resolved = color.resolve(in: environment)
        func encode(_ linear: Float) -> Float {
            let value = max(0, min(1, linear))
            return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        let alpha = max(0, min(1, resolved.opacity))
        return SIMD4(encode(resolved.linearRed) * alpha, encode(resolved.linearGreen) * alpha,
                     encode(resolved.linearBlue) * alpha, alpha)
    }

    func apply(configuration: MetalBarConfiguration, colors: [SIMD4<Float>], track: SIMD4<Float>, animated: Bool, pad: CGFloat) {
        let valueChanged = configuration.segments.map(\.fraction) != self.configuration.segments.map(\.fraction)
        self.configuration = configuration
        self.colors = colors
        trackColor = track
        self.animated = animated
        self.pad = pad

        var cumulative: Float = 0
        var ends = SIMD3<Float>.zero
        for index in 0 ..< 3 {
            if index < configuration.segments.count {
                cumulative = min(1, cumulative + Float(max(0, configuration.segments[index].fraction)))
            }
            ends[index] = cumulative
        }
        targetEnds = ends
        if !hasShown || !animated {
            // Primeira vez: cresce do zero (com movimento) ou aparece pronta.
            shownEnds = animated ? .zero : ends
        }
        if animated, configuration.sheenSegment != nil, valueChanged || !hasShown {
            sheenStart = CACurrentMediaTime() + (hasShown ? 0 : 0.35)
        }
        hasShown = true
        refreshLoop()
    }

    /// Roda o laço de quadros só enquanto algo se move.
    private func refreshLoop() {
        let moving = animated && (needsMotion || configuration.flowing || configuration.indeterminate || sheenActive)
        if moving, window != nil {
            if isPaused {
                lastFrame = nil
                isPaused = false
            }
        } else {
            isPaused = true
            needsDisplay = true
        }
    }

    private var needsMotion: Bool {
        let delta = abs(targetEnds - shownEnds)
        return max(delta.x, max(delta.y, delta.z)) > 0.0005
    }

    private var sheenActive: Bool {
        guard let sheenStart else { return false }
        return CACurrentMediaTime() - sheenStart < Self.sheenDuration * Self.sheenPasses
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Popover fechado: sem janela, para; reaberto: o brilho passa de novo.
        if window != nil, configuration.sheenSegment != nil, animated {
            sheenStart = CACurrentMediaTime() + 0.25
        }
        refreshLoop()
    }

    func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) {
        needsDisplay = true
    }

    func draw(in view: MTKView) {
        guard let renderer = MetalBarRenderer.shared else { return }
        let now = CACurrentMediaTime()
        let dt = lastFrame.map { min(0.05, now - $0) } ?? (1.0 / 60)
        lastFrame = now
        if animated {
            // Amortecimento crítico (sem passar do alvo).
            let k = Float(1 - exp(-dt * 9))
            shownEnds += (targetEnds - shownEnds) * k
            if !needsMotion { shownEnds = targetEnds }
        } else {
            shownEnds = targetEnds
        }
        renderer.draw(uniforms(time: now - clockStart, scale: window?.backingScaleFactor ?? 2, size: drawableSize), in: view)
        if isPaused == false, !(needsMotion || configuration.flowing || configuration.indeterminate || sheenActive) {
            isPaused = true
        }
    }

    func uniforms(time: CFTimeInterval, scale: CGFloat, size: CGSize) -> MetalBarRenderer.Uniforms {
        var uniforms = MetalBarRenderer.Uniforms()
        uniforms.ends = SIMD4(shownEnds.x, shownEnds.y, shownEnds.z, 0)
        uniforms.color0 = colors.indices.contains(0) ? colors[0] : .zero
        uniforms.color1 = colors.indices.contains(1) ? colors[1] : .zero
        uniforms.color2 = colors.indices.contains(2) ? colors[2] : .zero
        uniforms.track = trackColor
        uniforms.geometry = SIMD4(Float(size.width), Float(size.height), Float(pad * scale),
                                  Float(configuration.cornerRadius * scale))
        var sheen: Float = 0, phase: Float = 0
        if animated, let sheenStart, let segment = configuration.sheenSegment {
            let elapsed = CACurrentMediaTime() - sheenStart
            if elapsed >= 0, elapsed < Self.sheenDuration * Self.sheenPasses {
                phase = Float(elapsed.truncatingRemainder(dividingBy: Self.sheenDuration) / Self.sheenDuration)
                sheen = 1
            }
            uniforms.animation = SIMD4(Float(time), sheen, phase, Float(segment))
        } else {
            uniforms.animation = SIMD4(Float(time), 0, 0, -1)
        }
        uniforms.effects = SIMD4(animated && configuration.flowing ? 1 : 0, Float(configuration.glow),
                                 Float(configuration.gap * scale),
                                 configuration.indeterminate ? (animated ? 1 : 0.5) : 0)
        return uniforms
    }

    /// Para retratos de desenvolvimento: a barra como está agora, fora da tela.
    func snapshotImage() -> CGImage? {
        let scale = window?.backingScaleFactor ?? 2
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return MetalBarRenderer.shared?.image(uniforms(time: CACurrentMediaTime() - clockStart, scale: scale, size: size))
    }
}
