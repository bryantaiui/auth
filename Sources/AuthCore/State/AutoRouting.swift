import Foundation

enum BranchRouting: Codable, Equatable, Sendable {
    case automatic
    case locked(AgentRunChoice)
}

enum AutoRouting {
    enum Intent: String, Codable, Sendable {
        case quick, coding, implementation, reasoning, general

        func providerOrder(codexCanWrite: Bool) -> [AgentProvider] {
            switch self {
            case .quick: return [.antigravity, .claude, .codex]
            case .coding: return [.codex, .claude, .antigravity]
            case .implementation: return codexCanWrite ? [.codex, .claude, .antigravity] : [.claude, .antigravity, .codex]
            case .reasoning, .general: return [.claude, .codex, .antigravity]
            }
        }
    }

    struct Candidate: Equatable {
        let provider: AgentProvider
        let fixedChoice: AgentRunChoice?
        var conserveQuota = false

        init(_ provider: AgentProvider, fixedChoice: AgentRunChoice? = nil) {
            self.provider = provider
            self.fixedChoice = fixedChoice
        }
    }

    static func branchLock(from parent: BlockNode?, in document: CanvasDocument) -> AgentRunChoice? {
        var cursor = parent
        var visited = Set<UUID>()
        while let node = cursor, visited.insert(node.id).inserted {
            switch node.branchRouting {
            case .locked(let choice): return choice
            case .automatic: return nil
            case nil: cursor = document.block(node.parentId)
            }
        }
        return nil
    }

    static func candidates(intent: Intent, parent: BlockNode?, lock: AgentRunChoice?,
                           codexCanWrite: Bool = false, quota: (AgentProvider) -> RoutingQuota = { _ in .available },
                           providerAvailable: (AgentProvider) -> Bool) -> [Candidate] {
        if let lock { return [Candidate(lock.provider, fixedChoice: lock)] }
        var list = intent.providerOrder(codexCanWrite: codexCanWrite).map { Candidate($0) }
        if let parent, parent.status == .completed || parent.status == .cancelled {
            let continuation = AgentRunChoice(provider: parent.agent, model: parent.modelId, effort: parent.effortLevel)
            list.removeAll { $0.provider == parent.agent }
            list.insert(Candidate(parent.agent, fixedChoice: continuation), at: 0)
        }
        let possible = list.filter { quota($0.provider) != .exhausted }
        let available = possible.filter { providerAvailable($0.provider) }
        let healthy = available.filter { quota($0.provider) == .available }
        let low = available.filter { quota($0.provider) == .low }.map { candidate in
            var candidate = candidate
            candidate.conserveQuota = true
            return candidate
        }
        return available.isEmpty ? Array(possible.prefix(1)) : healthy + low
    }

    static func choice(for candidate: Candidate, intent: Intent, catalog: AgentCatalog,
                       modelQuota: (AgentConfigChoice) -> RoutingQuota = { _ in .available }) -> AgentRunChoice {
        let models = catalog.modelOption
        let options = models?.options ?? []
        let available = options.filter { modelQuota($0) != .exhausted }
        let current = available.first { $0.value == models?.currentValue }
        let fixed = candidate.fixedChoice
        let knownFixed = options.first { $0.value == fixed?.model }
        let conserve = candidate.conserveQuota || knownFixed.map { modelQuota($0) != .available } == true
        func valid(_ value: String?, in option: AgentConfigOption?) -> String? {
            guard let value else { return nil }
            return option?.options.contains { $0.value == value } == true || option == nil ? value : nil
        }
        if let fixed, !conserve {
            let model = valid(fixed.model, in: models)
            return AgentRunChoice(provider: candidate.provider, model: model,
                                  effort: valid(fixed.effort, in: catalog.effortOption(for: model)))
        }

        let effectiveIntent: Intent = conserve ? .quick : intent
        let families: [String]
        switch (candidate.provider, effectiveIntent) {
        case (.antigravity, .quick): families = ["flash", "hydrogen"]
        case (.antigravity, .reasoning), (.antigravity, .coding), (.antigravity, .implementation): families = ["pro", "ultra"]
        case (.claude, .quick): families = ["haiku", "sonnet"]
        case (.claude, .reasoning): families = ["opus", "sonnet"]
        case (.claude, _): families = ["sonnet"]
        case (.codex, .quick): families = ["mini", "spark"]
        default: families = []
        }
        func preferred(in choices: [AgentConfigChoice], families: [String]) -> AgentConfigChoice? {
            families.lazy.compactMap { family in
                choices.first { "\($0.name) \($0.value)".lowercased().contains(family) }
            }.first
        }
        let first = preferred(in: available, families: families) ?? current ?? available.first
        let healthy = available.filter { modelQuota($0) == .available }
        let lighten = conserve || first.map { modelQuota($0) == .low } == true
        let lightFamilies: [String]
        switch candidate.provider {
        case .antigravity: lightFamilies = ["flash", "hydrogen"]
        case .claude: lightFamilies = ["haiku", "sonnet"]
        case .codex: lightFamilies = ["mini", "spark"]
        }
        let chosen = lighten ? (preferred(in: healthy, families: lightFamilies) ?? healthy.first ?? first) : first
        let model = chosen?.value ?? (options.isEmpty ? models?.currentValue : nil)
        let efforts = catalog.effortOption(for: model)
        let levels: [String]
        switch lighten ? .quick : effectiveIntent {
        case .quick: levels = ["minimal", "low", "medium"]
        case .coding, .implementation, .reasoning: levels = ["high", "medium"]
        case .general: levels = ["medium", "low"]
        }
        let effort = levels.lazy.compactMap { level in
            efforts?.options.first { $0.value.lowercased() == level || $0.name.lowercased() == level }
        }.first?.value
        return AgentRunChoice(provider: candidate.provider, model: model, effort: effort)
    }

    static func permitsFallback(error: Error, sentPrompt: Bool, observedWork: Bool) -> Bool {
        guard !observedWork, let error = error as? ACPError else { return false }
        switch error {
        case .binaryMissing, .launchFailed, .processExited, .timeout:
            return !sentPrompt
        case .rpc(let code, let message, let data):
            let kind = FailureClassifier.classify(message: message).kind
            if kind == .providerRefused { return false }
            if code == 401 || UsageLimit.from(error: error) != nil || data?["errorKind"]?.string == "authentication_required" { return true }
            return [.authentication, .quotaExhausted, .rateLimited, .modelUnavailable].contains(kind)
        default:
            return false
        }
    }

    static func intent(for prompt: String) -> Intent {
        let words = tokens(prompt)
        let terms = Set(words)
        let coding: Set<String> = ["debug", "refactor", "implement", "repository", "compile", "stacktrace",
                                   "traceback", "regression", "bug", "codebase", "repo", "kompilasi"]
        let deep: Set<String> = ["prove", "derive", "tradeoffs", "architecture", "evaluate", "synthesize",
                                 "diagnose", "uncertainty", "race", "buktikan", "arsitektur"]
        let changes: Set<String> = ["implement", "refactor", "fix", "patch", "add", "update", "remove", "perbaiki", "tambahkan"]
        if let first = words.first, changes.contains(first),
           !terms.isDisjoint(with: coding.union(["file", "files", "tests", "code", "function", "app", "aplikasi", "button", "tombol", "ui"])) {
            return .implementation
        }
        if !terms.isDisjoint(with: coding) {
            if !terms.isDisjoint(with: ["define", "definition", "translate", "terjemahkan"]) && words.count <= 14 {
                return .quick
            }
            return .coding
        }
        if !terms.isDisjoint(with: deep) { return .reasoning }
        if words.count <= 16 && (words.count <= 3 || !terms.isDisjoint(with:
            ["translate", "define", "briefly", "spell", "convert", "terjemahkan", "singkat", "arti"])) { return .quick }
        return classifier.predict(words)
    }

    private static func tokens(_ text: String) -> [String] {
        String(text.prefix(2_048)).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// A small multinomial Naive Bayes model trained on task examples. It runs only when
    /// the fast rules are inconclusive and receives the prompt text alone.
    private struct Classifier {
        struct Class {
            let intent: Intent
            let frequency: [String: Int]
            let tokenCount: Int
        }

        let classes: [Class]
        let vocabulary: Set<String>

        init(_ examples: [(Intent, [String])]) {
            classes = examples.map { intent, examples in
                let words = examples.flatMap(AutoRouting.tokens)
                var frequency: [String: Int] = [:]
                for word in words { frequency[word, default: 0] += 1 }
                return Class(intent: intent, frequency: frequency, tokenCount: words.count)
            }
            vocabulary = Set(classes.flatMap { $0.frequency.keys })
        }

        func predict(_ words: [String]) -> Intent {
            let known = Set(words).intersection(vocabulary)
            guard !known.isEmpty else { return .general }
            let ranked = classes.map { item in
                let denominator = Double(item.tokenCount + vocabulary.count)
                let score = known.reduce(0.0) { $0 + log(Double(item.frequency[$1, default: 0] + 1) / denominator) }
                return (intent: item.intent, score: score)
            }.sorted { $0.score > $1.score }
            guard ranked[0].score - ranked[1].score >= 0.45 else { return .general }
            return ranked[0].intent
        }
    }

    private static let classifier = Classifier([
        (.quick, ["hello good morning how are you", "summarize this paragraph in one sentence",
                  "rewrite this politely with fewer words", "give me a short answer", "what does this word mean",
                  "apa kabar jelaskan dengan singkat", "tolong ringkas jadi satu kalimat", "convert units to metric"]),
        (.coding, ["fix the tests and update the source files", "find why the build fails in the app",
                   "add a button to the settings page", "change the function and run the tests",
                   "review the pull request for broken behavior", "make the endpoint return JSON",
                   "perbaiki file dan jalankan pengujian", "tambahkan tombol ke aplikasi"]),
        (.reasoning, ["compare the possible causes and weigh the evidence", "reason step by step through the constraints",
                      "analyze the assumptions and implications", "create a robust strategy under conflicting constraints",
                      "work through this difficult math problem", "explain the mechanism and compare alternatives",
                      "analisis bukti dan bandingkan pilihan yang paling masuk akal", "buat rencana berdasarkan kendala"]),
        (.general, ["write a thoughtful email with a friendly tone", "brainstorm names for a personal project",
                    "help me prepare for a presentation", "write a story with an interesting character",
                    "make a study guide based on these notes", "give me several ideas for a design",
                    "buat cerita dengan gaya yang ramah", "bantu saya belajar dengan contoh"])
    ])
}

extension WorkspaceController {
    func autoRoutingQuota(_ provider: AgentProvider) -> RoutingQuota {
        if preferences.autoQuotaReset?[provider.rawValue].map({ $0 > Date() }) == true { return .exhausted }
        let account = quotaService.routingQuota(for: provider)
        let models = agents.catalog(provider).modelOption?.options.filter { !["auto", "default"].contains($0.value) } ?? []
        if !models.isEmpty, models.allSatisfy({ autoModelQuota(provider, model: $0) == .exhausted }) {
            return .exhausted
        }
        return account
    }

    func autoModelChoice(_ candidate: AutoRouting.Candidate, intent: AutoRouting.Intent,
                         catalog: AgentCatalog, locked: Bool) -> AgentRunChoice {
        AutoRouting.choice(for: candidate, intent: intent, catalog: catalog) { model in
            locked ? .available : autoModelQuota(candidate.provider, model: model)
        }
    }

    private func autoModelQuota(_ provider: AgentProvider, model: AgentConfigChoice) -> RoutingQuota {
        if provider == .claude {
            let identity = "\(model.name) \(model.value)".lowercased()
            if let family = ["opus", "sonnet"].first(where: identity.contains),
               preferences.autoQuotaReset?["claude/\(family)"].map({ $0 > Date() }) == true {
                return .exhausted
            }
        }
        return quotaService.routingQuota(for: provider, model: model)
    }

    func rememberAutoQuota(_ provider: AgentProvider, failure: FailureClassification,
                           modelFamily: String? = nil, at date: Date = Date()) {
        guard let reset = UsageLimit.cooldown(for: failure, reportedAt: date), reset > Date() else { return }
        let key = modelFamily.map { "\(provider.rawValue)/\($0)" } ?? provider.rawValue
        var limits = (preferences.autoQuotaReset ?? [:]).filter { $0.value > Date() }
        guard limits[key].map({ $0 >= reset }) != true else { return }
        limits[key] = reset
        preferences.autoQuotaReset = limits
        savePreferences()
    }

    func autoProviderAvailable(_ provider: AgentProvider) -> Bool {
        switch agents.state(provider) {
        case .missing, .authNeeded: return false
        default: break
        }
        return true
    }
}
