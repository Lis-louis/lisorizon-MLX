// 会話の追加分（LoRA）と、画像の絵柄（LoRA）を学習する補助プログラム。1 回の仕事ごとに起動し、終わったら閉じる（メモリが確実に戻り、失敗してもアプリは落ちない）。
// 標準入力の 1 行目に仕事の JSON（TrainingJob か StyleJob）。その後は、wait への返事の "go" を 1 行ずつ。知らせは標準出力に 1 行ずつの JSON で書く。
import Darwin
import Foundation
import LisorizonEngine
import ServerCore

setvbuf(stdout, nil, _IOLBF, 0)
guard let line = readLine() else { exit(2) }
let style = try? JSONDecoder().decode(StyleJob.self, from: Data(line.utf8)), chat = try? JSONDecoder().decode(TrainingJob.self, from: Data(line.utf8))
do {
    if let style { try await StyleTrainer.run(style) } else if let chat { try await Trainer.run(chat) } else { exit(2) }
    Trainer.say(["event": .string("done")])
    fflush(stdout)
    _exit(0)
} catch {
    Trainer.say(["event": .string("error"), "message": .string((error as? APIError)?.message ?? error.localizedDescription)])
    fflush(stdout)
    _exit(1)
}
