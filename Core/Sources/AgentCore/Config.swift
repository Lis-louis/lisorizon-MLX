import Foundation
import ProtectionCore
import ServerCore

/// 保護の強さ
public enum ProtectionLevel: String, Codable, Sendable, CaseIterable {
    case gentle, balanced, loosest
    public var settings: ProtectionSettings { switch self { case .gentle: .gentle; case .balanced: .balanced; case .loosest: .loosest } }
}

/// 道具を使う前に、どこまで許すか
public enum ApprovalMode: String, Codable, Sendable, CaseIterable {
    /// 読む以外は毎回たずねる（おすすめ）
    case ask
    /// ファイルの書き換えは自動、コマンドはたずねる
    case autoEdit = "auto-edit"
    /// 囲いの中ならすべて自動
    case fullAuto = "full-auto"
}

/// Web で調べるときに使うところ
public enum SearchProvider: String, Codable, Sendable, CaseIterable {
    case duckduckgo, brave, searxng
}

/// 設定。アプリと CLI が同じファイル（config.json）を読む。
/// 書かれていない項目はおすすめの値になる（古いファイルや手で書いたファイルも読める）。
public struct AppConfig: Codable, Sendable, Equatable {
    public var general = General()
    public var protection = Protection()
    public var models = Models()
    public var chat = Chat()
    public var agent = Agent()
    public var web = Web()
    public var api = API()
    public var cli = CLI()
    /// モデルを読み込むメモリが足りないとき、使っていないプログラムを閉じて空ける
    public var memory = MemoryReclaim.Settings()
    /// 名前で切り替える設定のまとまり（CLI の --profile）
    public var profiles: [String: Profile] = [:]
    /// プロジェクト（会話のまとまり）
    public var projects: [Project] = []
    /// 決まった時刻に AI に頼むこと
    public var schedules: [Schedule] = []
    /// 会話で答えに使う資料
    public var library = LibrarySettings()

    public init() {}

    public struct LibrarySettings: Codable, Sendable, Equatable {
        public var folders: [String] = []
        public init() {}
    }

    public struct General: Codable, Sendable, Equatable {
        /// 画面の言葉（auto なら Mac の言語に合わせる）
        public var language = LanguageChoice.auto
        /// 窓を閉じてもメニューバーで動き続ける
        public var keepRunning = false
        /// 新しい版が出たら知らせる（1 日に 1 回、GitHub に問い合わせる）
        public var checkUpdates = true
        /// ログインしたら、窓を出さずに API を始める（初めからオン。2026-12-14）
        public var openAtLogin = true
        public init() {}
    }
    public struct Protection: Codable, Sendable, Equatable {
        public var level = ProtectionLevel.balanced
        public init() {}
    }
    public struct Models: Codable, Sendable, Equatable {
        /// モデルを置くフォルダ（nil ならアプリの標準の場所）
        public var folder: String?
        /// モデルに使ってよいメモリの割合（%）
        public var memoryPercent = 70
        /// 利用条件に同意した、試験的なモデル
        public var accepted: [String] = []
        /// 使わないまま、この分数がたったらモデルをメモリから降ろす
        public var unloadAfterMinutes = 10
        /// モデルごとの読み込み方（auto・text・vision）
        public var vision: [String: String] = [:]
        public init() {}
        public static let memoryRange = 50...85
        public static let unloadRange = 1...240
    }
    public struct Chat: Codable, Sendable, Equatable {
        public var contextMode = ContextMode.auto
        /// 手動のときの上限（字句数）
        public var contextTokens = 16_384
        /// 手動のときも、作業ではメモリの上限まで大きくする
        public var growForWork = true
        /// 返事の長さの上限（字句数）
        public var maxOutputTokens = 4_096
        public var temperature = 0.7
        /// 自分への指示（いつも AI に渡す）
        public var instructions = ""
        /// 覚えておくことを使う
        public var memory = true
        /// 上限に近づいたら、それまでの会話を要約して縮める
        public var autoCompact = true
        /// 会話を保存する
        public var saveHistory = true
        /// 前に使ったモデル（画面と CLI で、指定が無いときに使う）
        public var model: String?
        public init() {}
        public static let outputRange = 256...8_192
    }
    public struct Agent: Codable, Sendable, Equatable {
        /// 会話で道具を使う
        public var tools = true
        public var approval = ApprovalMode.ask
        /// 道具ごとのオン・オフ（書かれていない道具はおすすめの値）
        public var enabled: [String: Bool] = [:]
        /// ふだんの会話で、ファイルを読んだり整理したりしてよいフォルダ
        public var folders: [String] = []
        /// 作業モードのコマンドに、ネットを使わせる
        public var commandNetwork = false
        /// コマンドの時間の上限（秒）
        public var commandTimeout = 120
        /// 1 回の頼みで道具を使ってよい回数
        public var maxSteps = 20
        /// MCP（外の道具）
        public var mcp: [MCPServer] = []
        /// スキルごとのオン・オフ（書かれていないスキルはオン）
        public var skills: [String: Bool] = [:]
        /// フック（道具の前・後、返事のあとに動かすコマンド）
        public var hooks: [Hook] = []
        public init() {}
    }
    public struct Web: Codable, Sendable, Equatable {
        /// Web で調べる（Mac の外のネットにつながる。初めは切ってある）
        public var enabled = false
        public var provider = SearchProvider.duckduckgo
        public var braveKey = ""
        public var searxngURL = ""
        public init() {}
    }
    public struct API: Codable, Sendable, Equatable {
        public var port = 8081
        /// 次に開いたときも API を始める
        public var enabled = false
        /// 頼みに書かれた名前でモデルを読み込む
        public var autoLoad = true
        public var requireKey = false
        public init() {}
    }
    public struct CLI: Codable, Sendable, Equatable {
        /// 端末の lisorizon コマンドを入れておく（初めからオン。「外す」でオフになる。2026-12-14）
        public var install = true
        /// 動いていなければ、アプリを窓なしで起こす
        public var launchApp = true
        /// 端末で考えた過程を見せる
        public var showThinking = false
        /// 端末の言葉："auto"（Mac に合わせる）・"ja"・"en"
        public var language = "auto"
        /// 頼みに合うモデルがほかにあれば、送る前に切り替えるか聞く
        public var suggestModel = true
        public init() {}
    }
    public struct Profile: Codable, Sendable, Equatable {
        public var model: String?
        public var temperature: Double?
        public var approval: ApprovalMode?
        public var instructions: String?
        public var tools: Bool?
        public init(model: String? = nil, temperature: Double? = nil, approval: ApprovalMode? = nil, instructions: String? = nil, tools: Bool? = nil) {
            self.model = model; self.temperature = temperature; self.approval = approval; self.instructions = instructions; self.tools = tools
        }
    }

    /// 安全な範囲に直した値
    public var normalized: AppConfig {
        var c = self
        c.models.memoryPercent = min(max(models.memoryPercent, Models.memoryRange.lowerBound), Models.memoryRange.upperBound)
        c.models.unloadAfterMinutes = min(max(models.unloadAfterMinutes, Models.unloadRange.lowerBound), Models.unloadRange.upperBound)
        c.chat.contextTokens = min(max(chat.contextTokens, ContextPlanner.floor), ContextPlanner.ceiling)
        c.chat.maxOutputTokens = min(max(chat.maxOutputTokens, Chat.outputRange.lowerBound), Chat.outputRange.upperBound)
        c.chat.temperature = chat.temperature.isFinite ? min(max(chat.temperature, 0), 2) : 0.7
        c.agent.commandTimeout = min(max(agent.commandTimeout, 5), 3600)
        c.agent.maxSteps = min(max(agent.maxSteps, 1), 100)
        if !(1024...65535).contains(api.port) { c.api.port = 8081 }
        c.memory = memory.normalized
        return c
    }

    /// 項目ごとのおすすめに戻す
    public mutating func reset(_ section: String) {
        let d = AppConfig()
        switch section {
        case "general": let language = general.language; general = d.general; general.language = language
        case "skills": agent.skills = [:]
        case "protection": protection = d.protection
        case "models": let folder = models.folder; models = d.models; models.folder = folder
        case "chat": let model = chat.model; chat = d.chat; chat.model = model
        case "agent":
            let mcp = agent.mcp, folders = agent.folders, hooks = agent.hooks
            agent = d.agent; agent.mcp = mcp; agent.folders = folders; agent.hooks = hooks
        case "web": let key = web.braveKey, url = web.searxngURL; web = d.web; web.braveKey = key; web.searxngURL = url
        case "api": api = d.api
        case "cli": cli = d.cli
        case "memory": let registered = memory.registered; memory = d.memory; memory.registered = registered
        default: break
        }
    }
    public static let sections = ["general", "protection", "models", "chat", "agent", "web", "api", "cli", "memory"]
}

/// MCP の道具をくれるもの。command なら標準入出力で、url なら HTTP（Streamable HTTP）でつなぐ
public struct MCPServer: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var command: String
    public var args: [String] = []
    public var env: [String: String] = [:]
    /// HTTP でつなぐときの住所
    public var url: String?
    /// HTTP でつなぐときに添える見出し（Authorization など）
    public var headers: [String: String] = [:]
    public var enabled = true
    public var id: String { name }
    public init(name: String, command: String = "", args: [String] = [], env: [String: String] = [:],
                url: String? = nil, headers: [String: String] = [:], enabled: Bool = true) {
        self.name = name; self.command = command; self.args = args; self.env = env; self.url = url; self.headers = headers; self.enabled = enabled
    }
    /// HTTP でつなぐ住所（空なら nil）
    public var httpURL: String? {
        guard let u = url?.trimmingCharacters(in: .whitespaces), !u.isEmpty else { return nil }
        return u
    }
    enum CodingKeys: String, CodingKey { case name, command, args, env, url, headers, enabled }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name); try c.encode(command, forKey: .command); try c.encode(args, forKey: .args)
        try c.encode(env, forKey: .env); try c.encodeIfPresent(httpURL, forKey: .url)
        if !headers.isEmpty { try c.encode(headers, forKey: .headers) }
        try c.encode(enabled, forKey: .enabled)
    }
}

// 書かれていない項目をおすすめの値で埋める（Swift の自動の読み方は、項目が欠けると失敗する）
extension AppConfig {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        general = try c.decodeIfPresent(General.self, forKey: .general) ?? d.general
        protection = try c.decodeIfPresent(Protection.self, forKey: .protection) ?? d.protection
        models = try c.decodeIfPresent(Models.self, forKey: .models) ?? d.models
        chat = try c.decodeIfPresent(Chat.self, forKey: .chat) ?? d.chat
        agent = try c.decodeIfPresent(Agent.self, forKey: .agent) ?? d.agent
        web = try c.decodeIfPresent(Web.self, forKey: .web) ?? d.web
        api = try c.decodeIfPresent(API.self, forKey: .api) ?? d.api
        cli = try c.decodeIfPresent(CLI.self, forKey: .cli) ?? d.cli
        memory = try c.decodeIfPresent(MemoryReclaim.Settings.self, forKey: .memory) ?? d.memory
        profiles = try c.decodeIfPresent([String: Profile].self, forKey: .profiles) ?? [:]
        projects = try c.decodeIfPresent([Project].self, forKey: .projects) ?? []
        schedules = try c.decodeIfPresent([Schedule].self, forKey: .schedules) ?? []
        library = try c.decodeIfPresent(LibrarySettings.self, forKey: .library) ?? d.library
    }
}
extension AppConfig.General {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = (try? c.decodeIfPresent(LanguageChoice.self, forKey: .language)) ?? .auto
        keepRunning = try c.decodeIfPresent(Bool.self, forKey: .keepRunning) ?? false
        checkUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkUpdates) ?? true
        openAtLogin = try c.decodeIfPresent(Bool.self, forKey: .openAtLogin) ?? true
    }
}
extension AppConfig.Protection {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = (try? c.decodeIfPresent(ProtectionLevel.self, forKey: .level)) ?? .balanced
    }
}
extension AppConfig.Models {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        memoryPercent = try c.decodeIfPresent(Int.self, forKey: .memoryPercent) ?? d.memoryPercent
        unloadAfterMinutes = try c.decodeIfPresent(Int.self, forKey: .unloadAfterMinutes) ?? d.unloadAfterMinutes
        vision = try c.decodeIfPresent([String: String].self, forKey: .vision) ?? [:]
        accepted = try c.decodeIfPresent([String].self, forKey: .accepted) ?? []
    }
}
extension AppConfig.Chat {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
        contextMode = (try? c.decodeIfPresent(ContextMode.self, forKey: .contextMode)) ?? d.contextMode
        contextTokens = try c.decodeIfPresent(Int.self, forKey: .contextTokens) ?? d.contextTokens
        growForWork = try c.decodeIfPresent(Bool.self, forKey: .growForWork) ?? d.growForWork
        maxOutputTokens = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? d.maxOutputTokens
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? d.temperature
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? d.instructions
        memory = try c.decodeIfPresent(Bool.self, forKey: .memory) ?? d.memory
        autoCompact = try c.decodeIfPresent(Bool.self, forKey: .autoCompact) ?? d.autoCompact
        saveHistory = try c.decodeIfPresent(Bool.self, forKey: .saveHistory) ?? d.saveHistory
        model = try c.decodeIfPresent(String.self, forKey: .model)
    }
}
extension AppConfig.Agent {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
        tools = try c.decodeIfPresent(Bool.self, forKey: .tools) ?? d.tools
        approval = (try? c.decodeIfPresent(ApprovalMode.self, forKey: .approval)) ?? d.approval
        enabled = try c.decodeIfPresent([String: Bool].self, forKey: .enabled) ?? [:]
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
        commandNetwork = try c.decodeIfPresent(Bool.self, forKey: .commandNetwork) ?? d.commandNetwork
        commandTimeout = try c.decodeIfPresent(Int.self, forKey: .commandTimeout) ?? d.commandTimeout
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps) ?? d.maxSteps
        mcp = try c.decodeIfPresent([MCPServer].self, forKey: .mcp) ?? []
        skills = try c.decodeIfPresent([String: Bool].self, forKey: .skills) ?? [:]
        hooks = try c.decodeIfPresent([Hook].self, forKey: .hooks) ?? []
    }
}
extension AppConfig.Web {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        provider = (try? c.decodeIfPresent(SearchProvider.self, forKey: .provider)) ?? d.provider
        braveKey = try c.decodeIfPresent(String.self, forKey: .braveKey) ?? ""
        searxngURL = try c.decodeIfPresent(String.self, forKey: .searxngURL) ?? ""
    }
}
extension AppConfig.API {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        autoLoad = try c.decodeIfPresent(Bool.self, forKey: .autoLoad) ?? d.autoLoad
        requireKey = try c.decodeIfPresent(Bool.self, forKey: .requireKey) ?? d.requireKey
    }
}
extension AppConfig.CLI {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self()
        install = try c.decodeIfPresent(Bool.self, forKey: .install) ?? d.install
        launchApp = try c.decodeIfPresent(Bool.self, forKey: .launchApp) ?? d.launchApp
        showThinking = try c.decodeIfPresent(Bool.self, forKey: .showThinking) ?? d.showThinking
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? d.language
        suggestModel = try c.decodeIfPresent(Bool.self, forKey: .suggestModel) ?? d.suggestModel
    }
}
extension MCPServer {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        args = try c.decodeIfPresent([String].self, forKey: .args) ?? []
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        url = try c.decodeIfPresent(String.self, forKey: .url)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

/// アプリと CLI が使う場所
public enum Paths {
    /// ~/Library/Application Support/lisorizon-MLX（試験などで LISORIZON_HOME に替えられる）
    public static var home: URL {
        if let h = ProcessInfo.processInfo.environment["LISORIZON_HOME"], !h.isEmpty { return URL(fileURLWithPath: h, isDirectory: true) }
        return URL.applicationSupportDirectory.appending(path: "lisorizon-MLX", directoryHint: .isDirectory)
    }
    public static var config: URL { home.appending(path: "config.json") }
    public static var keys: URL { home.appending(path: "keys.json") }
    /// CLI がアプリの API を使うための鍵（この Mac の利用者だけが読める）
    public static var cliToken: URL { home.appending(path: "cli-token") }
    public static var conversations: URL { home.appending(path: "conversations", directoryHint: .isDirectory) }
    public static var memory: URL { home.appending(path: "memory.json") }
    /// モデルの読み込み・待ち・降ろしの記録
    public static var modelLog: URL { home.appending(path: "logs/models.log") }
    /// 閉じたブラウザのタブ（開き直すため。この Mac の利用者だけが読める）
    public static var closedTabs: URL { home.appending(path: "closed-tabs.json") }
    /// 試験など、ふだんと別の場所で動かしているか（ログイン時の起動・CLI のリンクなど、Mac 全体のものに触らない）
    public static var isCustomHome: Bool { !(ProcessInfo.processInfo.environment["LISORIZON_HOME"] ?? "").isEmpty }
    /// 利用者のスキル（SKILL.md のフォルダ）
    public static var skills: URL { home.appending(path: "skills", directoryHint: .isDirectory) }
    /// ファイルの変更の控え（チェックポイント）
    public static var checkpoints: URL { home.appending(path: "checkpoints", directoryHint: .isDirectory) }
    public static var defaultModels: URL { home.appending(path: "models", directoryHint: .isDirectory) }

    /// この利用者だけが読み書きできるファイルとして書く
    public static func writePrivate(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// 設定ファイルを読み書きする
public enum ConfigFile {
    public static func load(_ url: URL = Paths.config) -> AppConfig? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(AppConfig.self, from: d))?.normalized
    }
    public static func save(_ config: AppConfig, to url: URL = Paths.config) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try Paths.writePrivate(try e.encode(config.normalized), to: url)
    }

    /// 値が無いと JSON に出ない項目（まだ決めていないもの）
    static let optionalKeys: Set<String> = ["models.folder", "chat.model"]

    /// 「chat.temperature」のような名前で値を読む
    public static func get(_ config: AppConfig, _ path: String) throws -> JSON {
        var node = try json(config)
        for key in path.split(separator: ".").map(String.init) where !key.isEmpty {
            guard let next = node[key] else {
                if optionalKeys.contains(path) { return .null }
                throw ConfigError.unknownKey(path)
            }
            node = next
        }
        return node
    }

    /// 「chat.temperature」のような名前で値を変える。値は JSON として読み、読めなければ文字として扱う
    public static func set(_ config: AppConfig, _ path: String, _ raw: String) throws -> AppConfig {
        let keys = path.split(separator: ".").map(String.init)
        guard !keys.isEmpty, keys.allSatisfy({ !$0.isEmpty }) else { throw ConfigError.unknownKey(path) }
        let value = JSON(text: raw) ?? .string(raw)
        let root = try json(config)
        // 項目のまとまりの中身は自由（profiles・vision・enabled）。それ以外は、もとからある名前だけ
        let open = ["profiles", "models.vision", "agent.enabled", "agent.skills"]
        func put(_ node: JSON, _ rest: ArraySlice<String>, _ prefix: String) throws -> JSON {
            guard let key = rest.first else { return value }
            guard case .object(var o) = node else { throw ConfigError.unknownKey(path) }
            let here = prefix.isEmpty ? key : prefix + "." + key
            if o[key] == nil && !open.contains(where: { prefix == $0 || prefix.hasPrefix($0 + ".") }) && !optionalKeys.contains(here) { throw ConfigError.unknownKey(path) }
            o[key] = try put(o[key] ?? .object([:]), rest.dropFirst(), here)
            return .object(o)
        }
        let changed = try put(root, keys[...], "")
        let result: AppConfig
        do { result = try JSONDecoder().decode(AppConfig.self, from: Data(changed.text.utf8)).normalized }
        catch { throw ConfigError.badValue(path, raw) }
        // 選べる値の外（approval に "whatever" など）は、読めても標準に戻るので断る
        if case .string(let wanted) = value, (try? get(result, path)) != .string(wanted) { throw ConfigError.badValue(path, raw) }
        return result
    }

    static func json(_ config: AppConfig) throws -> JSON {
        guard let j = JSON(text: String(decoding: try JSONEncoder().encode(config), as: UTF8.self)) else { throw ConfigError.unknownKey("") }
        return j
    }
}

public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case unknownKey(String)
    case badValue(String, String)
    public var description: String {
        switch self {
        case .unknownKey(let k): "unknown setting: \(k)"
        case .badValue(let k, let v): "invalid value for \(k): \(v)"
        }
    }
}
