import Foundation
import Security
import Observation

/// Keep the credential out of preferences, the model catalog and the run journal.
enum RouterKey {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.rootwise.whycode.next.openrouter",
        kSecAttrAccount as String: "claude-code"
    ]

    static func read() throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { throw RouterError.missing }
        guard status == errSecSuccess, let bytes = item as? Data,
              let value = String(data: bytes, encoding: .utf8), !value.isEmpty else { throw RouterError.keychain }
        return value
    }

    static func save(_ value: String?) throws {
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw RouterError.keychain }
            return
        }
        let fields: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw RouterError.keychain }
    }
}

enum RouterError: String, Error {
    case keychain = "Can’t access Keychain"
    case missing = "Add an OpenRouter key"
    case invalid = "Invalid or revoked key"
    case expired = "Key expired"
    case offline = "Can’t reach OpenRouter"
    case unavailable = "Key details unavailable"
    case models = "No Claude models available"
    case empty = "Key limit reached"
    case noFunds = "No credits left"
    case busy = "Try again shortly"
}

struct RouterAccount: Equatable {
    let remaining: Double?
    let expires: Date?

    var credits: Double? = nil

    static func funds(_ data: Data) -> Double? {
        struct Response: Decodable {
            struct Credits: Decodable { let total_credits: Double; let total_usage: Double }
            let data: Credits
        }
        guard let value = try? JSONDecoder().decode(Response.self, from: data).data else { return nil }
        return max(0, value.total_credits - value.total_usage)
    }

    static func dollars(_ amount: Double) -> String {
        if amount > 0 && amount < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
    }

    var balance: String {
        if let credits { return Self.dollars(min(credits, remaining ?? credits)) + " available" }
        if let remaining { return "Key limit · " + Self.dollars(remaining) + " left" }
        return "Balance unavailable"
    }

    var details: String {
        let funds = credits.map { "Account " + Self.dollars($0) } ?? "Account balance unavailable"
        let cap = remaining.map { Self.dollars($0) + " left on key" } ?? "No key limit"
        return funds + " · " + cap
    }

    static func parse(_ data: Data, now: Date = Date()) throws -> Self {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["data"] as? [String: Any] else { throw RouterError.unavailable }
        let expires = (info["expires_at"] as? String).flatMap(WeeklyLimits.date)
        if let expires, expires <= now { throw RouterError.expired }
        let amount = info["limit_remaining"] as? Double
        guard amount != nil || info["limit"] is NSNull else { throw RouterError.unavailable }
        return Self(remaining: amount.map { max(0, $0) }, expires: expires)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum RouterAPI {
    static func fetch(_ path: String, key: String) async throws -> Data {
        guard key.hasPrefix("sk-or-"), key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw RouterError.invalid }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/" + path)!, timeoutInterval: 15)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401, 403: throw RouterError.invalid
        case 429: throw RouterError.busy
        default: throw RouterError.unavailable
        }
    }

    static func catalog(_ data: Data) throws -> [HarnessModel] {
        struct Catalog: Decodable {
            struct Entry: Decodable { let id: String; let name: String; let supported_parameters: [String]? }
            let data: [Entry]
        }
        let entries = try JSONDecoder().decode(Catalog.self, from: data).data
        let models = entries.compactMap { item -> HarnessModel? in
            guard item.id.hasPrefix("anthropic/claude-"), !item.id.contains(":") else { return nil }
            let levels = item.supported_parameters?.contains("reasoning") == true ? ["low", "medium", "high"] : []
            return HarnessModel(id: item.id, name: item.name.replacingOccurrences(of: "Anthropic: Claude ", with: ""),
                                efforts: levels, defaultEffort: levels.isEmpty ? nil : "medium")
        }
        guard !models.isEmpty else { throw RouterError.models }
        return models.sorted { $0.id == "anthropic/claude-fable-5.2" && $1.id != $0.id }
    }

    static func inspect(_ key: String, _ cached: [HarnessModel]) async throws -> (RouterAccount, [HarnessModel]) {
        var account = try await RouterAccount.parse(fetch("key", key: key))
        // Many inference keys lack credit-reading permission. A 403 here says
        // nothing about whether the key itself works.
        if let data = try? await fetch("credits", key: key) { account.credits = RouterAccount.funds(data) }
        if !cached.isEmpty { return (account, cached) }
        return try await (account, catalog(fetch("models/user", key: key)))
    }
}

/// A draft key is only committed once OpenRouter has accepted it. A failed
/// replacement must leave the working key, its balance and its route intact.
@Observable final class RouterConnection {
    static let mode = "claude.openRouter"
    private(set) var active: Bool
    private(set) var hasKey: Bool
    private(set) var checking = false
    private(set) var account: RouterAccount?
    private(set) var models: [HarnessModel] = []
    private(set) var issue: RouterError?
    private(set) var checked: Date?
    private let store: UserDefaults
    private let read: () throws -> String
    private let write: (String?) throws -> Void
    private let inspect: (String, [HarnessModel]) async throws -> (RouterAccount, [HarnessModel])

    init(store: UserDefaults, read: @escaping () throws -> String = RouterKey.read,
         write: @escaping (String?) throws -> Void = RouterKey.save,
         inspect: @escaping (String, [HarnessModel]) async throws -> (RouterAccount, [HarnessModel]) = RouterAPI.inspect) {
        self.store = store
        self.read = read
        self.write = write
        self.inspect = inspect
        active = store.bool(forKey: Self.mode)
        hasKey = store.bool(forKey: "claude.hasRouterKey") || store.bool(forKey: Self.mode)
    }

    var problem: RouterError? {
        if let expires = account?.expires, expires <= Date() { return .expired }
        if let issue { return issue }
        if account?.credits == 0 { return .noFunds }
        if account?.remaining == 0 { return .empty }
        return nil
    }

    var summary: String {
        if let problem { return problem.rawValue }
        return account?.balance ?? "Checking…"
    }

    func credential() throws -> String {
        guard hasKey, account != nil, problem == nil else { throw problem ?? RouterError.missing }
        return try read()
    }

    @MainActor func connect(_ draft: String? = nil, reloadModels: Bool = false, makeDefault: Bool = true) async throws {
        guard !checking else { throw RouterError.busy }
        checking = true
        defer { checking = false }
        do {
            let key: String
            if let draft { key = draft.trimmingCharacters(in: .whitespacesAndNewlines) }
            else {
                // Keychain may wait for a system consent dialog after an app update.
                key = try await Task.detached(priority: .userInitiated) { [read] in try read() }.value
                try Task.checkCancellation()
            }
            let response = try await inspect(key, draft == nil && !reloadModels ? models : [])
            try Task.checkCancellation()
            if draft != nil { try write(key) }
            hasKey = true
            store.set(true, forKey: "claude.hasRouterKey")
            account = response.0
            models = response.1
            checked = Date()
            issue = nil
            if makeDefault {
                active = true
                store.set(true, forKey: Self.mode)
            }
        } catch {
            let failure = error as? RouterError ?? .offline
            if draft == nil, hasKey, !Task.isCancelled {
                account = nil
                issue = failure
                checked = Date()
            }
            throw failure
        }
    }

    @MainActor func refresh(olderThan age: TimeInterval = 0, reloadModels: Bool = false, forAgent: Bool = false) async {
        guard active || (hasKey && forAgent), !checking, Date().timeIntervalSince(checked ?? .distantPast) >= age else { return }
        try? await connect(reloadModels: reloadModels, makeDefault: false)
    }

    func subscription(removeKey: Bool = false) throws {
        guard !checking else { throw RouterError.busy }
        if removeKey {
            try write(nil)
            hasKey = false
            store.removeObject(forKey: "claude.hasRouterKey")
        }
        store.set(false, forKey: Self.mode)
        active = false
        guard removeKey else { return }
        account = nil
        models = []
        checked = nil
        issue = nil
    }
}

/// One independent review. The key is passed only to the Claude process,
/// never to a login shell, a tool, a command line or a Codex conversation.
struct ClaudeReview {
    let path: String
    let model: String
    let effort: String
    private let key: String?
    var usesAPI: Bool { key != nil }

    let writable: Bool
    init(choice: HarnessChoice, harnesses: Harnesses, writable: Bool = false) throws {
        self.writable = writable
        guard choice.harness == .claude, let info = harnesses.info(for: choice), let path = info.path,
              let model = info.models.first(where: { $0.id == choice.model }) else {
            throw choice.usesAPI ? harnesses.router.problem ?? RouterError.models : RouterError.models
        }
        self.path = path
        self.model = model.id
        effort = model.efforts.contains(choice.effort) ? choice.effort : model.defaultEffort ?? ""
        key = choice.usesAPI ? try harnesses.router.credential() : nil
    }

    var arguments: [String] { arguments(stream: false) }

    func arguments(stream: Bool) -> [String] {
        let tools = writable ? "Read,Glob,Grep,Edit,Write" : "Read,Glob,Grep"
        let allowed = writable ? "Read,Glob,Grep,Edit(./**),Write(./**)" : tools
        var args = ["-p", "--model", model, "--output-format", stream ? "stream-json" : "json", "--safe-mode",
                    "--disable-slash-commands", "--tools", tools, "--allowedTools", allowed,
                    "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#, "--permission-mode", "dontAsk",
                    "--no-session-persistence"]
        if stream { args.append("--verbose") }
        if !effort.isEmpty { args += ["--effort", effort] }
        if key != nil { args += ["--setting-sources", ""] }
        return args
    }

    func environment(config: URL) -> [String: String] {
        let allowed = ["HOME","USER","PATH","LANG","TMPDIR","SHELL","LOGNAME","LC_ALL","HTTPS_PROXY","HTTP_PROXY","NO_PROXY"]
        var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        if let key {
            env["CLAUDE_CONFIG_DIR"] = config.path
            env["ANTHROPIC_BASE_URL"] = "https://openrouter.ai/api"
            env["ANTHROPIC_AUTH_TOKEN"] = key
            env["ANTHROPIC_API_KEY"] = ""
            env["ANTHROPIC_MODEL"] = model
            env["CLAUDE_CODE_DISABLE_1H_PROMPT_CACHE"] = "1"
        }
        return env
    }

    static let unavailable = "Claude Code could not answer. Check its connection in Settings."

    static func answer(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["is_error"] as? Bool == false,
              let result = object["result"] as? String, !result.isEmpty else {
            return unavailable
        }
        return result
    }
}
