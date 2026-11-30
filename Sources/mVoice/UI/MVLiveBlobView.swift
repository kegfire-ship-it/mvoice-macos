import MetalKit
import SwiftUI

/// The living mVoice drop on its dark tile (design/blob-logo.html, design/ui/mic-test.html):
/// a glossy lilac blob that keeps changing shape and shimmering. Drawn by one Metal fragment
/// shader compiled from source at runtime, so the build needs no .metal file.
///
/// Appearance: nothing is visible until the first frame is on screen. Then the tile fades in with a
/// small scale-up and the drop grows inside with a small spring. `level` (0…1, microphone) makes the
/// drop bigger, wobblier, brighter and faster shimmering.
struct MVLiveBlobTile: View {
    var size: CGFloat
    var level: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        let radius = self.size * 0.225
        MVLiveBlobMetalView(level: Float(min(max(self.level, 0), 1)), reduceMotion: self.reduceMotion) {
            self.shown = true
        }
        .frame(width: self.size, height: self.size)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color(red: 0.08, green: 0.08, blue: 0.28))
                .shadow(color: Color(red: 0.24, green: 0.16, blue: 0.78).opacity(0.30), radius: self.size * 0.13, y: self.size * 0.1)
                .opacity(self.shown ? 1 : 0)
        )
        // not 0: a fully transparent view may get no frames, and the first frame is what reveals it
        .opacity(self.shown ? 1 : 0.001)
        .scaleEffect(self.shown || self.reduceMotion ? 1 : 0.86)
        .animation(self.reduceMotion ? .easeOut(duration: 0.3) : .spring(response: 0.7, dampingFraction: 0.72), value: self.shown)
        .accessibilityHidden(true)
    }
}

private struct MVLiveBlobMetalView: NSViewRepresentable {
    var level: Float
    var reduceMotion: Bool
    var onFirstFrame: () -> Void

    func makeCoordinator() -> MVLiveBlobRenderer { MVLiveBlobRenderer() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.layer?.isOpaque = false
        context.coordinator.attach(to: view)
        context.coordinator.onFirstFrame = self.onFirstFrame
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.targetLevel = self.level
        context.coordinator.reduceMotion = self.reduceMotion
        context.coordinator.onFirstFrame = self.onFirstFrame
    }

    static func dismantleNSView(_ view: MTKView, coordinator: MVLiveBlobRenderer) {
        view.isPaused = true
        view.delegate = nil
    }
}

private struct MVLiveBlobUniforms {
    var res: SIMD2<Float>
    var time: Float
    var level: Float
    var grow: Float
    var appear: Float
}

@MainActor
final class MVLiveBlobRenderer: NSObject, MTKViewDelegate {
    var targetLevel: Float = 0
    var reduceMotion = false
    var onFirstFrame: (() -> Void)?

    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var level: Float = 0
    private var time: Float = 10
    private var last: CFTimeInterval?
    private var start: CFTimeInterval?

    func attach(to view: MTKView) {
        guard let device = view.device else { return }
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "mvBlobVertex")
            desc.fragmentFunction = library.makeFunction(name: "mvBlobFragment")
            let color = desc.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            // the shader returns premultiplied colour (transparent outside the rounded tile)
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            self.pipeline = try device.makeRenderPipelineState(descriptor: desc)
            self.queue = device.makeCommandQueue()
            view.delegate = self
        } catch {
            NSLog("mVoice live blob: shader failed: \(error)")
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let queue,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(0, now - (self.last ?? now))))
        self.last = now

        // level: fast attack, slow release; louder shimmers faster
        let tau: Float = self.targetLevel > self.level ? 0.06 : 0.22
        self.level += (self.targetLevel - self.level) * (1 - exp(-dt / tau))
        self.time += dt * (1 + 2.2 * self.level)

        var grow: Float = 0.0001, appear: Float = 0
        if let start {
            let e = Float(now - start)
            if self.reduceMotion {
                grow = 1; appear = 1
            } else {
                grow = max(0.0001, Self.easeOutBack(Self.clamp((e - 0.18) / 1.0)))
                appear = Self.clamp((e - 0.1) / 0.9)
            }
        }

        var u = MVLiveBlobUniforms(
            res: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            time: self.time, level: self.level, grow: grow, appear: appear
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<MVLiveBlobUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)

        if self.start == nil {
            // the empty tile is on screen now: start growing and let SwiftUI fade it in
            buffer.addScheduledHandler { _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.start == nil else { return }
                    self.start = CACurrentMediaTime()
                    self.onFirstFrame?()
                }
            }
        }
        buffer.commit()
    }

    private static func clamp(_ x: Float) -> Float { min(1, max(0, x)) }
    private static func easeOutBack(_ t: Float) -> Float {
        let c1: Float = 1.5, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }

    // Port of the WebGL shader in design/ui/mic-test.html (+ the rounded tile mask).
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct U { float2 res; float time; float level; float grow; float appear; };
    struct VOut { float4 pos [[position]]; };

    vertex VOut mvBlobVertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        VOut o; o.pos = float4(p[vid], 0, 1); return o;
    }

    static float blobRadius(float2 p, float t, float level, float grow) {
        float a = atan2(p.y, p.x);
        float k = 1.0 + 2.2 * level;
        float r = 0.54;
        r += k * 0.026 * sin(2.0 * a + t * 0.61 + 1.3);
        r += k * 0.018 * sin(3.0 * a - t * 0.83 + 0.4);
        r += k * 0.012 * sin(4.0 * a + t * 1.07 + 2.1);
        r += k * 0.007 * sin(5.0 * a - t * 1.31 + 4.0);
        r += k * 0.004 * sin(7.0 * a + t * 1.73);
        r *= 1.0 + 0.025 * sin(t * 0.47) + 0.015 * sin(t * 0.29 + 1.0);
        r *= 0.92 + 0.22 * level;
        return max(r * grow, 1e-3);
    }

    static float field(float2 p, float t, float level, float grow) {
        return length(p) / blobRadius(p, t, level, grow);
    }

    static float3 hue(float x) { return 0.5 + 0.5 * cos(6.2831 * (x + float3(0.0, 0.33, 0.67))); }

    fragment float4 mvBlobFragment(VOut in [[stage_in]], constant U &u [[buffer(0)]]) {
        float2 fc = float2(in.pos.x, u.res.y - in.pos.y);          // y up, like WebGL
        float2 uv = (fc - 0.5 * u.res) / (0.5 * min(u.res.x, u.res.y));
        float t = u.time, lv = u.level, gr = u.grow;

        float2 c = float2(0.035 * sin(t * 0.37) + 0.02 * sin(t * 0.91 + 2.0),
                          0.03 * sin(t * 0.53 + 1.0) + 0.015 * sin(t * 1.17));
        float2 p = uv - c;

        float3 bgTop = float3(0.13, 0.13, 0.42);
        float3 bgBot = float3(0.05, 0.05, 0.20);
        float3 col = mix(bgBot, bgTop, smoothstep(-1.1, 1.1, uv.y - uv.x * 0.3));
        col *= 1.0 - 0.25 * dot(uv * 0.7, uv * 0.7);

        float d = field(p, t, lv, gr);

        float glow = exp(-max(d - 1.0, 0.0) * 3.2);
        col += float3(0.30, 0.22, 0.85) * glow * (0.35 + 0.55 * lv) * u.appear;
        col += float3(0.75, 0.30, 0.90) * exp(-max(d - 1.0, 0.0) * 7.0) * 0.18 * smoothstep(0.2, -0.6, p.y) * u.appear;

        float aa = max(fwidth(d) * 1.2, 1e-4);
        float inside = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, d);

        if (inside > 0.0) {
            float e = 0.002;
            float2 g = float2(field(p + float2(e, 0), t, lv, gr) - field(p - float2(e, 0), t, lv, gr),
                              field(p + float2(0, e), t, lv, gr) - field(p - float2(0, e), t, lv, gr));
            float2 dir = normalize(g + 1e-6);
            float dd = clamp(d, 0.0, 0.999);
            float h = pow(1.0 - dd * dd, 0.42);
            float3 n = normalize(float3(dir * dd, h));
            n.xy += 0.035 * float2(sin(p.y * 7.0 + t * 1.3), cos(p.x * 6.0 - t * 1.1));
            n = normalize(n);

            float3 V = float3(0, 0, 1);
            float3 L = normalize(float3(-0.55, 0.65, 0.75));
            float wrap = clamp(dot(n, L) * 0.5 + 0.5, 0.0, 1.0);

            float3 deep  = float3(0.22, 0.16, 0.80);
            float3 mid   = float3(0.46, 0.44, 1.00);
            float3 light = float3(0.62, 0.66, 1.00);
            float3 base = mix(deep, mid, smoothstep(0.1, 0.7, wrap));
            base = mix(base, light, smoothstep(0.75, 1.0, wrap));

            float3 Lb = normalize(float3(0.55, -0.7, 0.35));
            float bounce = pow(max(dot(n, Lb), 0.0), 2.4);
            base += float3(0.80, 0.22, 0.90) * bounce * (0.55 + 0.45 * lv);

            float fres = pow(1.0 - max(n.z, 0.0), 2.6);
            float ang = atan2(n.y, n.x);
            float3 irid = hue(ang * 0.16 + t * 0.05 + 0.62);
            irid = mix(irid, float3(0.55, 0.85, 1.0), smoothstep(0.2, 1.0, dot(n.xy, normalize(float2(-0.6, 0.8)))) * 0.6);
            base += irid * fres * (0.30 + 0.35 * lv);

            float swirl = sin(p.x * 4.0 + sin(p.y * 3.0 + t * 0.7) * 1.5 + t * 0.4) * sin(p.y * 3.5 - t * 0.5);
            base += hue(swirl * 0.15 + 0.7 + t * 0.03) * 0.06 * (1.0 - fres);

            float3 R = reflect(-L, n);
            float sp = max(dot(R, V), 0.0);
            base += float3(0.70, 0.75, 1.0) * pow(sp, 9.0) * 0.30;
            base += float3(1.0) * pow(sp, 70.0) * 1.2;

            float3 R2 = reflect(-normalize(float3(0.6, -0.5, 0.6)), n);
            base += float3(1.0, 0.8, 1.0) * pow(max(dot(R2, V), 0.0), 60.0) * 0.35;

            base += float3(0.60, 0.55, 1.0) * smoothstep(0.92, 1.0, d) * 0.18;
            col = mix(col, base, inside);
        }

        col += (fract(sin(dot(fc, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255.0;

        // rounded tile: corner radius 22.5% of the side (0.45 in -1…1 units)
        float rr = 0.45;
        float2 q = abs(uv) - (1.0 - rr);
        float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rr;
        float px = 2.0 / min(u.res.x, u.res.y);
        float alpha = 1.0 - smoothstep(-px, px, sd);
        return float4(col * alpha, alpha);
    }
    """
}
