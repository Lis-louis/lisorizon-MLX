// 会話の追加分（LoRA）を学習する補助プログラム。1 回の仕事ごとに起動し、終わったら閉じる（メモリが確実に戻り、失敗してもアプリは落ちない）。
// 標準入力の 1 行目に仕事の JSON（TrainingJob）。その後は、wait への返事の "go" を 1 行ずつ。知らせは標準出力に 1 行ずつの JSON で書く。
import Darwin
import Foundation
import LisorizonEngine
import ServerCore

setvbuf(stdout, nil, _IOLBF, 0)
guard let line = readLine(), let job = try? JSONDecoder().decode(TrainingJob.self, from: Data(line.utf8)) else { exit(2) }
do {
    try await Trainer.run(job)
    Trainer.say(["event": .string("done")])
    fflush(stdout)
    _exit(0)
} catch {
    Trainer.say(["event": .string("error"), "message": .string((error as? APIError)?.message ?? error.localizedDescription)])
    fflush(stdout)
    _exit(1)
}
