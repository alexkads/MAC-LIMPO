import SwiftUI
import XCTest
@testable import MAC_LIMPO

@MainActor
final class MetalBarTests: XCTestCase {
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (data[0], data[1], data[2], data[3])
    }

    private func uniforms(ends: SIMD4<Float>, flow: Float = 0, glow: Float = 0, pad: Float = 0,
                          sheen: Float = 0, phase: Float = 0) -> MetalBarRenderer.Uniforms {
        var uniforms = MetalBarRenderer.Uniforms()
        uniforms.ends = ends
        uniforms.color0 = SIMD4(1, 0, 0, 1) // vermelho
        uniforms.color1 = SIMD4(0, 0, 1, 1) // azul
        uniforms.track = SIMD4(0, 0.5, 0, 0.5) // verde, meio transparente (pré-multiplicado)
        uniforms.geometry = SIMD4(200 + pad * 2, 20 + pad * 2, pad, 6)
        uniforms.animation = SIMD4(0.4, sheen, phase, sheen > 0 ? 1 : -1)
        uniforms.effects = SIMD4(flow, glow, 4, 0)
        return uniforms
    }

    /// O shader compila (em tempo de execução, a partir da string) e cada
    /// segmento sai na sua cor, com o trilho depois e cantos transparentes.
    func testShaderCompilesAndDrawsSegments() throws {
        let renderer = try XCTUnwrap(MetalBarRenderer.shared, "Metal indisponível ou shader da barra com erro")
        let image = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(0.4, 0.7, 0.7, 0))))
        let used = pixel(image, 40, 10), cleanable = pixel(image, 110, 10), free = pixel(image, 180, 10)
        XCTAssertGreaterThan(used.r, 230); XCTAssertLessThan(used.b, 20)
        XCTAssertGreaterThan(cleanable.b, 230); XCTAssertLessThan(cleanable.r, 20)
        XCTAssertGreaterThan(free.g, 100); XCTAssertLessThan(free.a, 160)
        // Vão de 4 px antes do segundo segmento mostra o trilho.
        let gap = pixel(image, 78, 10)
        XCTAssertLessThan(gap.r, 30)
        // Canto arredondado: fora do raio, transparente.
        XCTAssertEqual(pixel(image, 0, 0).a, 0)
    }

    /// O fluxo de "limpando" ilumina a frente do preenchimento.
    func testFlowBrightensTheFront() throws {
        let renderer = try XCTUnwrap(MetalBarRenderer.shared)
        let still = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(0.5, 0.5, 0.5, 0))))
        let flowing = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(0.5, 0.5, 0.5, 0), flow: 1)))
        let front = pixel(flowing, 98, 10), before = pixel(still, 98, 10)
        XCTAssertGreaterThan(Int(front.g) + Int(front.b), Int(before.g) + Int(before.b) + 40)
    }

    /// O brilho passa só sobre o segmento escolhido.
    func testSheenOnlyTouchesItsSegment() throws {
        let renderer = try XCTUnwrap(MetalBarRenderer.shared)
        // Fase em que a faixa de luz está sobre x ≈ 110 (segundo segmento).
        let lit = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(0.4, 0.7, 0.7, 0), sheen: 1, phase: 0.52)))
        let plain = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(0.4, 0.7, 0.7, 0))))
        XCTAssertGreaterThan(Int(pixel(lit, 112, 10).r), Int(pixel(plain, 112, 10).r) + 40)
        XCTAssertEqual(pixel(lit, 40, 10).g, pixel(plain, 40, 10).g)
    }

    /// Halo dos temas neon: aparece fora do retângulo só com `glow`.
    func testGlowDrawsOutsideOnlyWhenOn() throws {
        let renderer = try XCTUnwrap(MetalBarRenderer.shared)
        let off = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(1, 1, 1, 0), pad: 6)))
        let on = try XCTUnwrap(renderer.image(uniforms(ends: SIMD4(1, 1, 1, 0), glow: 1, pad: 6)))
        XCTAssertEqual(pixel(off, 100, 2).a, 0)
        XCTAssertGreaterThan(pixel(on, 100, 2).a, 20)
    }

    /// Com Reduzir Movimento a view não anima: mostra o valor final de cara,
    /// sem brilho nem fluxo.
    func testReduceMotionShowsFinalValueWithoutEffects() throws {
        try XCTSkipIf(MetalBarRenderer.shared == nil)
        let view = MetalBarView()
        let configuration = MetalBarConfiguration(
            segments: [.init(fraction: 0.3, color: .red), .init(fraction: 0.2, color: .blue)],
            track: .gray, sheenSegment: 1, flowing: true
        )
        view.apply(configuration: configuration, colors: [SIMD4(1, 0, 0, 1), SIMD4(0, 0, 1, 1)], track: .zero,
                   animated: false, pad: 0)
        let uniforms = view.uniforms(time: 1, scale: 2, size: CGSize(width: 200, height: 20))
        XCTAssertEqual(uniforms.ends.x, 0.3, accuracy: 0.0001)
        XCTAssertEqual(uniforms.ends.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual(uniforms.animation.y, 0) // sem brilho
        XCTAssertEqual(uniforms.effects.x, 0) // sem fluxo
        XCTAssertTrue(view.isPaused)
    }

    /// Com movimento, a barra parte do zero e cresce até o valor.
    func testAnimatedBarGrowsFromZero() throws {
        try XCTSkipIf(MetalBarRenderer.shared == nil)
        let view = MetalBarView()
        let configuration = MetalBarConfiguration(segments: [.init(fraction: 0.6, color: .red)], track: .gray)
        view.apply(configuration: configuration, colors: [SIMD4(1, 0, 0, 1)], track: .zero, animated: true, pad: 0)
        XCTAssertEqual(view.uniforms(time: 0, scale: 2, size: CGSize(width: 200, height: 20)).ends.x, 0)
    }

    /// Cores do SwiftUI viram sRGB pré-multiplicado.
    func testColorsArePremultipliedSRGB() {
        let environment = EnvironmentValues()
        let red = MetalBarView.premultiplied(Color(red: 1, green: 0, blue: 0), in: environment)
        XCTAssertEqual(red.x, 1, accuracy: 0.01)
        XCTAssertEqual(red.w, 1, accuracy: 0.01)
        let half = MetalBarView.premultiplied(Color(red: 1, green: 1, blue: 1).opacity(0.5), in: environment)
        XCTAssertEqual(half.x, 0.5, accuracy: 0.02)
        XCTAssertEqual(half.w, 0.5, accuracy: 0.02)
    }
}
