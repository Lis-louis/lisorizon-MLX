// 取り込んだ部品が使う小さな道具（lisorizon-MLX で足したもの）。標準出力は親とのやり取りに使うので、知らせは標準エラーへ
import Foundation
import MLX

enum Flux2Debug {
    static func log(_ m: @autoclosure () -> String) {}
    static func verbose(_ m: @autoclosure () -> String) {}
    static func info(_ m: @autoclosure () -> String) {}
    static func isEnabled(_ l: Level) -> Bool { false }
    enum Level { case verbose, info, warning, error }
    static func warning(_ m: @autoclosure () -> String) { FileHandle.standardError.write(Data((m() + "\n").utf8)) }
    static func error(_ m: @autoclosure () -> String) { warning(m()) }
}
typealias FluxDebug = Flux2Debug

public enum KleinVariant {
    case klein4B
    /// 文を読むモデルの、使う層
    var hiddenStateLayers: [Int] { [9, 18, 27] }
}

public struct TextEncoderMemoryConfig {
    var evalFrequency: Int, clearCacheOnEval: Bool
    static let disabled = TextEncoderMemoryConfig(evalFrequency: 0, clearCacheOnEval: false)
    static let aggressive = TextEncoderMemoryConfig(evalFrequency: 4, clearCacheOnEval: true)
}

/// 文を 1 回読むだけなので、控えは使わない
public final class KVCache {
    var length: Int { 0 }
    func update(keys: MLXArray, values: MLXArray) -> (MLXArray, MLXArray) { (keys, values) }
}

enum SafetensorsDirectory {
    static func filesToLoad(at d: URL, singleFilePrefixes: [String] = []) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0.hasSuffix(".safetensors") && !$0.hasPrefix(".") }.sorted()
    }
}

public enum Flux2Error: LocalizedError {
    case modelNotLoaded(String)
    public var errorDescription: String? { if case .modelNotLoaded(let m) = self { m } else { nil } }
}

/// 途中の計算を残さず、勾配を求めるときに計算し直す（メモリが大きく減り、計算は約 2 倍）。
/// 勾配が届いてから計算し直すよう、入力に「0 × 届いた勾配」を足して順番を付ける。付けないと、全部の層を先に計算し直してメモリが減らない
func checkpoint(_ f: @escaping ([MLXArray]) -> [MLXArray]) -> ([MLXArray]) -> [MLXArray] {
    CustomFunction {
        Forward(f)
        VJP { primals, cotangents in
            let gate = cotangents.reduce(MLXArray(Float(0))) { $0 + $1.sum().asType(.float32) } * 0
            return vjp(f, primals: primals.map { $0.dtype.isFloatingPoint ? $0 + gate.asType($0.dtype) : $0 }, cotangents: cotangents).1
        }
    }
}
