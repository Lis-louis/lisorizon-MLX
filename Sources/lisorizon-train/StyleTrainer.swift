import CoreGraphics
import FluxParts
import Foundation
import ImageIO
import LisorizonEngine
import MLX
import MLXNN
import MLXOptimizers
import MLXRandom
import ServerCore
import Tokenizers

/// 画像のモデルに絵柄（LoRA）を覚えさせる。24 GB の Mac に収めるため、画像と文を先に数値にして部品を降ろし、本体は縮めたまま追加分だけを学ぶ
enum StyleTrainer {
    private struct State: Codable { var step: Int }

    /// 縮めた層に、追加分を足したもの
    final class StyleLinear: QuantizedLinear {
        @ParameterInfo(key: "lora_a") var loraA: MLXArray
        @ParameterInfo(key: "lora_b") var loraB: MLXArray
        init(_ l: QuantizedLinear, rank: Int) {
            let (o, i) = l.shape, s = 1 / sqrt(Float(i))
            _loraA.wrappedValue = MLXRandom.uniform(low: -s, high: s, [i, rank])
            _loraB.wrappedValue = MLXArray.zeros([rank, o])
            super.init(weight: l.weight, bias: l.bias, scales: l.scales, biases: l.biases, groupSize: l.groupSize, bits: l.bits, mode: l.mode)
            try? freeze()
        }
        override func freeze(recursive: Bool = true, keys: [String]? = nil, strict: Bool = false) throws {
            let k = (keys ?? filterMap(filter: Self.filterLocalParameters).flattened().map { $0.0 }).filter { $0 != "lora_a" && $0 != "lora_b" }
            try super.freeze(recursive: recursive, keys: k, strict: strict)
        }
        override func callAsFunction(_ x: MLXArray) -> MLXArray {
            let y = super.callAsFunction(x)
            return y + matmul(matmul(x.asType(.float32), loraA), loraB).asType(y.dtype)
        }
    }

    /// 真ん中を正方形に切り取り、-1〜1 の数にする。透けている所は白
    private static func pixels(_ url: URL, _ side: Int) throws -> MLXArray {
        // 向きの印（写真の回転）も直す
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let im = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side * 4] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw APIError(400, "could not read the image \(url.lastPathComponent)") }
        var b = [UInt8](repeating: 255, count: side * side * 4)
        try b.withUnsafeMutableBytes { m in
            guard let c = CGContext(data: m.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw APIError(500, "could not prepare the image \(url.lastPathComponent)") }
            c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: side, height: side))
            c.interpolationQuality = .high
            let k = Double(side) / Double(min(im.width, im.height)), w = Double(im.width) * k, h = Double(im.height) * k
            c.draw(im, in: CGRect(x: (Double(side) - w) / 2, y: (Double(side) - h) / 2, width: w, height: h))
        }
        var f = [Float](); f.reserveCapacity(side * side * 3)
        for p in 0..<(side * side) { for k in 0..<3 { f.append(Float(b[p * 4 + k]) / 127.5 - 1) } }
        return MLXArray(f, [1, side, side, 3]).transposed(0, 3, 1, 2)
    }

    static func run(_ job: StyleJob) async throws {
        Memory.cacheLimit = 256 << 20
        let parts = URL(fileURLWithPath: job.parts), folder = URL(fileURLWithPath: job.output), fm = FileManager.default
        let progress = folder.appending(path: "progress", directoryHint: .isDirectory)
        try fm.createDirectory(at: progress, withIntermediateDirectories: true)
        guard !job.styleImages.isEmpty, job.steps > 0 else { throw APIError(400, "there are no images to learn from") }
        /// 1 つ働いたら知らせ、親が Mac を休ませて「go」を返すまで待つ。親がいなくなったら終わる
        func rest() {
            Memory.clearCache()
            Trainer.say(["event": .string("wait")])
            guard readLine() != nil else { _exit(3) }
        }
        Trainer.say(["event": .string("progress"), "stage": .string("loading"), "done": .int(0), "total": .int(job.steps)])

        // 1. 画像と文を数値にする（続きから始めるときは、控えを使う）
        let cache = progress.appending(path: "inputs.safetensors"), n = job.styleImages.count
        var inputs = (try? loadArrays(url: cache)) ?? [:]
        if inputs.count != n * 2 {
            inputs = [:]
            do {
                let vae = AutoencoderKLFlux2()
                try Flux2WeightLoader.applyVAEWeights(try loadArrays(url: parts.appending(path: "vae.safetensors")), to: vae)
                for (i, x) in job.styleImages.enumerated() {
                    let l = LatentUtils.normalizeFlux2Latents(vae.encode(try pixels(URL(fileURLWithPath: x.path), job.side), samplePosterior: false))
                    eval(l); inputs["image\(i)"] = l; rest()
                }
            }
            Memory.clearCache()
            do {
                let text = parts.appending(path: "text")
                let encoder = KleinEmbeddingExtractor(model: try Qwen3ForCausalLM.load(from: text.path), tokenizer: try await AutoTokenizer.from(modelFolder: text), variant: .klein4B)
                for (i, x) in job.styleImages.enumerated() {
                    let e = try encoder.extractKleinEmbeddings(prompt: job.caption(x)); eval(e)
                    inputs["text\(i)"] = e; rest()
                }
            }
            Memory.clearCache()
            let tmp = progress.appending(path: "inputs.tmp.safetensors")
            try save(arrays: inputs, url: tmp); _ = try fm.replaceItemAt(cache, withItemAt: tmp)
        }
        let latents = (0..<n).map { inputs["image\($0)"]! }, texts = (0..<n).map { inputs["text\($0)"]! }

        // 2. 本体を縮めて読み、追加分を付ける
        let model = Flux2Transformer2DModel(config: Flux2Model.klein4BBase.transformerConfig, memoryOptimization: .aggressive)
        do {
            var w = try loadArrays(url: parts.appending(path: "transformer.safetensors"))
            try Flux2WeightLoader.applyTransformerWeights(&w, to: model)
        }
        quantize(model: model, groupSize: 64, bits: job.bits, filter: { p, m in (p.hasPrefix("transformerBlocks.") || p.hasPrefix("singleTransformerBlocks.")) && m is Linear })
        for (_, m) in model.leafModules().flattened() { eval(m.parameters()); Memory.clearCache() }
        try model.freeze(recursive: true)
        MLXRandom.seed(UInt64(job.seed))
        let added = model.leafModules().flattened().compactMap { (p, m) -> (String, Module)? in (m as? QuantizedLinear).map { (p, StyleLinear($0, rank: job.rank)) } }
        model.update(modules: ModuleChildren.unflattened(added))
        eval(model.trainableParameters())
        model.gradientCheckpointing = true
        rest()

        // 3. 学習
        func loss(_ m: Flux2Transformer2DModel, _ x: [MLXArray]) -> [MLXArray] {
            let y = m(hiddenStates: x[0], encoderHiddenStates: x[1], timestep: x[2], guidance: nil, imgIds: x[3], txtIds: x[4])
            return [(y.asType(.float32) - x[5]).square().mean()]
        }
        let ids = LatentUtils.combinePositionIDs(textLength: texts[0].dim(1), height: job.side, width: job.side)
        /// s：雑音の量（0 が元の絵、1 が雑音だけ）
        func input(_ i: Int, _ s: Float, _ key: UInt64) -> [MLXArray] {
            let noise = MLXRandom.normal(latents[i].shape, key: MLXRandom.key(key))
            return [LatentUtils.packLatents((1 - s) * latents[i] + s * noise), texts[i], MLXArray([s]), ids.imageIds.asType(.int32), ids.textIds.asType(.int32), LatentUtils.packLatents(noise - latents[i])]
        }
        /// いつも同じ画像と雑音で測る（回ごとのばらつきに隠れないように）
        func measure() -> Double {
            var sum = 0.0
            for k in 0..<4 { sum += Double(loss(model, input(k * n / 4, Float(k + 1) * 0.2, UInt64(k)))[0].item(Float.self)); rest() }
            return sum / 4
        }
        let current = progress.appending(path: "current.safetensors"), note = progress.appending(path: "state.json")
        func weights() -> [String: MLXArray] { Dictionary(uniqueKeysWithValues: model.trainableParameters().flattened()) }
        func keep(_ u: URL) throws {
            let tmp = u.deletingPathExtension().appendingPathExtension("tmp.safetensors")
            try save(arrays: weights(), url: tmp); _ = try fm.replaceItemAt(u, withItemAt: tmp)
        }
        func load(_ u: URL) throws { model.update(parameters: ModuleParameters.unflattened(try loadArrays(url: u))); eval(model.trainableParameters()) }
        var state = State(step: 0)
        if let d = try? Data(contentsOf: note), let s = try? JSONDecoder().decode(State.self, from: d), fm.fileExists(atPath: current.path) { try load(current); state = s }
        // 学習する前の値（進み具合の図の始まり）
        if state.step == 0 { Trainer.say(["event": .string("metric"), "step": .int(0), "loss": .double(0), "check": .double(measure())]) }

        let step = valueAndGrad(model: model, loss), optimizer = AdamW(learningRate: Float(job.rate), weightDecay: 0.01)
        let every = max(20, min(50, job.steps / 6))
        var recent: [Double] = []
        while state.step < job.steps {
            // 続きから始めても、同じ順番・同じ雑音になる
            var random = Steady(seed: UInt64(job.seed) &* 1_000_003 &+ UInt64(state.step / n))
            let order = Array(0..<n).shuffled(using: &random)
            random = Steady(seed: UInt64(job.seed) &* 7_919 &+ UInt64(state.step))
            // 雑音の少ない所（細部）と多い所（構図・色）を、半分ずつ
            let u = Float.random(in: 0..<1, using: &random), cubic = u * u * u, s = Bool.random(using: &random) ? cubic : 1 - cubic
            optimizer.learningRate = Float(job.rate * min(1, Double(state.step + 1) / 10))
            let (l, g) = step(model, input(order[state.step % n], s, random.next()))
            optimizer.update(model: model, gradients: clipGradNorm(gradients: g, maxNorm: 1).0)
            eval(model.trainableParameters(), optimizer.innerState(), l)
            let value = Double(l[0].item(Float.self))
            guard value.isFinite else { throw APIError(500, "training became unstable; choose a lighter strength") }
            recent.append(value); state.step += 1
            Trainer.say(["event": .string("progress"), "stage": .string("training"), "done": .int(state.step), "total": .int(job.steps)])
            rest()
            guard state.step % every == 0 || state.step == job.steps else { continue }
            let c = measure()
            Trainer.say(["event": .string("metric"), "step": .int(state.step), "loss": .double(recent.reduce(0, +) / Double(recent.count)), "check": .double(c)])
            recent = []
            try keep(current); try JSONEncoder().encode(state).write(to: note, options: .atomic)
        }
        // 点検の値は、絵柄がどれだけ移ったかとは別のもの。途中で値が良くても絵柄は弱いことがあるので、最後まで学んだものを使う
        let out = folder.appending(path: StyleInfo.weights), tmp = folder.appending(path: "style.tmp.safetensors")
        try save(arrays: try export(model, job.rank), url: tmp); _ = try fm.replaceItemAt(out, withItemAt: tmp)
        try? fm.removeItem(at: progress)
        Trainer.say(["event": .string("saved"), "path": .string(out.path), "seed": .int(job.seed)])
    }

    /// stable-diffusion.cpp がそのまま読める名前にする。元の形では q・k・v が 1 つの行列なので、3 つの追加分も 1 つにまとめる
    private static func export(_ model: Flux2Transformer2DModel, _ rank: Int) throws -> [String: MLXArray] {
        var layers: [String: StyleLinear] = [:], saved: [String: MLXArray] = [:]
        for (p, m) in model.leafModules().flattened() { if let l = m as? StyleLinear { layers[p] = l } }
        func put(_ name: String, _ from: [String]) throws {
            let l = try from.map { p in
                guard let x = layers.removeValue(forKey: p) else { throw APIError(500, "a trained layer is missing: \(p)") }
                return x
            }
            let sizes = l.map { $0.loraB.dim(1) }, total = sizes.reduce(0, +)
            var before = 0
            let up = zip(l, sizes).map { (x, size) -> MLXArray in
                defer { before += size }
                return concatenated([MLXArray.zeros([before, rank]), x.loraB.T, MLXArray.zeros([total - before - size, rank])], axis: 0)
            }
            saved["diffusion_model.\(name).lora_A.weight"] = concatenated(l.map { $0.loraA.T }, axis: 0).asType(.float16)
            saved["diffusion_model.\(name).lora_B.weight"] = concatenated(up, axis: 1).asType(.float16)
        }
        let config = Flux2Model.klein4BBase.transformerConfig
        for b in 0..<config.numLayers {
            let p = "transformerBlocks.\(b).", d = "double_blocks.\(b)."
            try put(d + "img_attn.qkv", ["toQ", "toK", "toV"].map { p + "attn." + $0 })
            try put(d + "txt_attn.qkv", ["addQProj", "addKProj", "addVProj"].map { p + "attn." + $0 })
            for (to, from) in [("img_attn.proj", "attn.toOut"), ("txt_attn.proj", "attn.toAddOut"), ("img_mlp.0", "ff.activation.proj"), ("img_mlp.2", "ff.linearOut"),
                               ("txt_mlp.0", "ffContext.activation.proj"), ("txt_mlp.2", "ffContext.linearOut")] { try put(d + to, [p + from]) }
        }
        for b in 0..<config.numSingleLayers {
            try put("single_blocks.\(b).linear1", ["singleTransformerBlocks.\(b).attn.toQkvMlp"])
            try put("single_blocks.\(b).linear2", ["singleTransformerBlocks.\(b).attn.toOut"])
        }
        guard layers.isEmpty else { throw APIError(500, "some trained layers could not be saved") }
        return saved
    }

    private struct Steady: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
