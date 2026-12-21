import SwiftUI

/// The orchestrator's card: which harness runs it, on which model, how hard it thinks, how fast.
/// Everything offered here is what the harnesses on this Mac reported; nothing is a fixed list.
struct OrchestratorCard: View {
    let harnesses: Harnesses
    let limits: WeeklyLimits
    /// The picker that is open.
    enum Picking { case harness, model, leader, colleagues }
    @State private var selectedColleague = 0
    @State private var picking: Picking?
    @State private var chatPointed = false
    @AppStorage private var harness: String
    @AppStorage private var model: String
    @AppStorage private var effort: String
    @AppStorage private var speed: String
    @AppStorage private var window: Int
    /// The chip that is open, and the one the pointer is on.
    @State private var open: Chip?
    @State private var under: Chip?
    @State private var inPanel = false
    @State private var sliding = false
    @State private var closing: Task<Void, Never>?
    var contextUsed: Int?
    var lastContext: CodexContext?
    var resumable = false

    private var measured: Int? {
        if let contextUsed { return contextUsed }
        guard let lastContext, lastContext.model == (boardAgent == nil ? harnesses.fit(saved) : saved).model else { return nil }
        return lastContext.used
    }

    private func needsCompact(_ size: Int) -> Bool {
        resumable && CodexContext.compactLimit(used: contextUsed, size: size) != nil
    }

    private func contextLabel(_ size: Int, _ model: HarnessModel) -> String {
        let base = Self.contextWords(used: measured, size: size, max: model.maxWindow)
        guard let measured else { return base }
        let source = resumable ? "Used" : "Last request"
        return base + ". \(source) \(measured) tokens" + (needsCompact(size) ? ". Compact on next send" : "")
    }
    /// A chip to show open from the start, for pictures.
    var showing: Chip?
    var showingPointed: Picking?
    /// The chat: whether its window is up, whether a reply is typed and unsent, and how to open it.
    var chatLit = false
    var unsent = false
    var openChat: () -> Void = {}
    // User-created cards share the grain renderer and controls but own their model in the workflow.
    @Environment(TaskDesk.self) private var desk: TaskDesk?
    var boardAgent: WorkflowNode?
    var busyAgent = false
    var discussionStatus: String?
    var editAgent: () -> Void = {}
    var chooseAgent: ((HarnessChoice, Int) -> Void)?

    /// The saved defaults this card starts from while nothing was chosen on it, as five more
    /// stored values, so the card follows the defaults as they change.
    @AppStorage private var baseHarness: String
    @AppStorage private var baseModel: String
    @AppStorage private var baseEffort: String
    @AppStorage private var baseSpeed: String
    @AppStorage private var baseWindow: Int
    /// The card's heading, and whether it has a chat to open and a look to switch.
    var title = "Orchestrator"
    var plain = false
    /// Set on a task card: only the controls are drawn, on the card's own ground, with no
    /// heading and no background. `trailing` stands at the end of the chips' row.
    var strip: CardSurface?
    private var inChat = false

    func chatPicker(_ surface: CardSurface) -> Self {
        var card = self
        card.strip = surface
        card.inChat = true
        return card
    }
    var trailing: AnyView?

    /// A project's orchestrator: its own choice, or the default orchestrator's until it has one.
    init(project: URL?, harnesses: Harnesses = .shared, limits: WeeklyLimits = .shared) {
        self.init(key: Self.key(for: project), inherit: NodeDefaults.orchestrator, harnesses: harnesses, limits: limits)
    }

    /// A choice kept under `key`. `inherit` names the defaults it follows until something is chosen.
    init(key: String, inherit: String? = nil, harnesses: Harnesses = .shared, limits: WeeklyLimits = .shared) {
        self.harnesses = harnesses
        self.limits = limits
        _harness = AppStorage(wrappedValue: "", key + ".harness")
        _model = AppStorage(wrappedValue: "", key + ".model")
        _effort = AppStorage(wrappedValue: "", key + ".effort")
        _speed = AppStorage(wrappedValue: "", key + ".speed")
        _window = AppStorage(wrappedValue: 0, key + ".window")
        let base = inherit ?? key
        _baseHarness = AppStorage(wrappedValue: "", base + ".harness")
        _baseModel = AppStorage(wrappedValue: "", base + ".model")
        _baseEffort = AppStorage(wrappedValue: "", base + ".effort")
        _baseSpeed = AppStorage(wrappedValue: "", base + ".speed")
        _baseWindow = AppStorage(wrappedValue: 0, base + ".window")
    }

    static func key(for project: URL?) -> String { "orchestrator." + (project?.path ?? "welcome") }

    private var saved: HarnessChoice {
        if let agent = boardAgent { return agent.member?.choice ?? HarnessChoice() }
        return harness.isEmpty
            ? HarnessChoice(harness: HarnessKind(rawValue: baseHarness), model: baseModel, effort: baseEffort, speed: baseSpeed, window: baseWindow)
            : HarnessChoice(harness: HarnessKind(rawValue: harness), model: model, effort: effort, speed: speed, window: window)
    }

    private func save(_ choice: HarnessChoice) {
        let fitted = harnesses.fit(choice)
        if let chooseAgent {
            chooseAgent(fitted, picking == .colleagues ? colleagueIndex + 1 : 0)
            return
        }
        harness = fitted.harness?.rawValue ?? ""
        model = fitted.model
        effort = fitted.effort
        speed = fitted.speed
        window = fitted.window
        harnesses.selectionChanged()
    }

    /// The choice saved for a project, or the default orchestrator's while the project has none,
    /// fitted to what the harnesses offer now.
    static func choice(for project: URL?, harnesses: Harnesses, store: UserDefaults = .standard) -> HarnessChoice {
        let own = NodeDefaults.choice(key(for: project), store: store)
        return harnesses.fit(own.harness == nil ? NodeDefaults.choice(NodeDefaults.orchestrator, store: store) : own)
    }

    /// Which of the three designs is shown. All three are live for now, to be tried side by side;
    /// the card's context menu switches between them.
    enum Look: String, CaseIterable { case passport, console, grain
        var title: String { self == .passport ? "Passport" : self == .console ? "Console" : "Grain" }
    }
    @AppStorage("orchestrator.look.v2") private var look = Look.grain.rawValue

    private struct Tone {
        var title = Color(white: 0.12), body = Color(white: 0.3), quiet = Color(white: 0.48), faint = Color(white: 0.78)
        static let dark = Tone(title: .white.opacity(0.97), body: .white.opacity(0.84), quiet: .white.opacity(0.66), faint: .white.opacity(0.3))
    }

    var body: some View {
        let choice = boardAgent == nil ? harnesses.fit(saved) : saved
        let info = harnesses.info(for: choice)
        let current = info?.models.first { $0.id == choice.model }
        let look = plain || boardAgent != nil ? Look.grain : Look(rawValue: look) ?? .console
        let checking = choice.harness.map(harnesses.busy.contains) ?? !harnesses.busy.isEmpty
        let status = Self.status(info, choice.harness, checking: checking)

        Group {
            if inChat {
                modelChip(choice, info, current)
                    .help("Choose harness, connection and model")
            } else if let strip {
                controls(choice, info, current, strip)
            } else {
                switch look {
                case .passport: passport(choice, info, current, status)
                case .console: console(choice, info, current, status)
                case .grain: grain(choice, info, current)
                }
            }
        }
        .frame(maxWidth: inChat ? nil : .infinity, maxHeight: strip == nil ? .infinity : nil, alignment: .topLeading)
        .contextMenu {
            if let boardAgent {
                Button(boardAgent.editTitle,
                       systemImage: "slider.horizontal.3", action: editAgent).disabled(busyAgent)
            } else if !plain, strip == nil { Picker("Card look", selection: $look) {
                ForEach(Look.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.inline) }
        }
        .onChange(of: busyAgent) { if busyAgent { picking = nil } }
        .onAppear {
            harnesses.refreshStale()
            if let showing { open = showing }
        }
        .task(id: boardAgent?.usesPaidModel == true || saved.usesAPI || (saved.harness == .claude && saved.model.isEmpty && harnesses.router.active)) {
            // The app keeps the weekly limits fresh itself; there is no refresh to press.
            while !Task.isCancelled {
                limits.refresh(connected, olderThan: 240)
                // A subscription card must not trigger a Keychain prompt for an unrelated account.
                let paid = boardAgent?.usesPaidModel == true || saved.usesAPI
                if paid || (saved.harness == .claude && saved.model.isEmpty && harnesses.router.active) {
                    await harnesses.router.refresh(olderThan: 240, forAgent: paid)
                }
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(strip == nil ? title : "Worker model")
    }

    private var connected: [HarnessKind] { harnesses.subscriptionKinds() }

    // MARK: A. Passport — the model chip above one quiet line.

    private func passport(_ choice: HarnessChoice, _ info: HarnessInfo?, _ current: HarnessModel?, _ status: String) -> some View {
        let tone = Tone()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                AgentCardHeading(mark: AgentMark.pinwheel, name: title)
                    .foregroundStyle(tone.title).lineLimit(1)
                    .padding([.top, .leading], -4).frame(height: 20)
                harnessMenu(choice) { HarnessLogo(kind: choice.harness, size: 20) }
            }
            modelChip(choice, info, current).padding(.top, 12)
            HStack(spacing: 6) {
                harnessMenu(choice) { Text(choice.label).foregroundStyle(tone.body) }
                if !choice.effort.isEmpty {
                    Text("·").foregroundStyle(tone.faint)
                    effortMenu(choice, current) { Text(Self.label(choice.effort)).foregroundStyle(tone.body) }
                }
                if current?.speeds.isEmpty == false {
                    Text("·").foregroundStyle(tone.faint)
                    speedButton(choice, current, tone)
                }
            }
            .font(.system(size: 13))
            .padding(.top, 5)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                // Beside the window size there is room for the last part only: when it was checked.
                Text(current?.window == nil ? status : status.components(separatedBy: " · ").last ?? status)
                    .font(.system(size: 11)).foregroundStyle(tone.quiet).lineLimit(1)
                Spacer(minLength: 0)
                if let current, let own = current.window { context(choice.window == 0 ? own : choice.window, current, tone) }
            }
        }
        .padding(16)
    }

    // MARK: B. Console — the model, then reasoning and context window as two sliders.

    @Environment(\.colorScheme) private var scheme

    private func console(_ choice: HarnessChoice, _ info: HarnessInfo?, _ current: HarnessModel?, _ status: String) -> some View {
        let tone = scheme == .dark ? Tone.dark : Tone()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                AgentCardHeading(mark: AgentMark.pinwheel, name: title)
                    .foregroundStyle(tone.title).lineLimit(1)
                    .padding([.top, .leading], -4).frame(height: 20)
                Spacer(minLength: 0)
                harnessMenu(choice) {
                    HStack(spacing: 6) {
                        Text(choice.label).font(.system(size: 11)).foregroundStyle(tone.body)
                        HarnessLogo(kind: choice.harness, size: 20)
                    }
                }
            }
            modelChip(choice, info, current).padding(.top, 10)
            Spacer(minLength: 0)
            sliders(choice, current, tone, dark: scheme == .dark)
            HStack(spacing: 6) {
                Text(status).font(.system(size: 11)).foregroundStyle(tone.quiet).lineLimit(1)
                Spacer(minLength: 0)
                speedButton(choice, current, tone)
            }
            .frame(height: 22)
            .padding(.top, 4)
        }
        .padding(16)
    }

    /// Reasoning and the context window, each a slider with its value on the right. Reasoning
    /// stops at the model's levels; the window moves in 8K steps between its smallest and largest.
    @ViewBuilder private func sliders(_ choice: HarnessChoice, _ model: HarnessModel?, _ tone: Tone, dark: Bool) -> some View {
        VStack(spacing: 0) {
            if let model, model.efforts.count > 1 {
                let levels = model.efforts, at = levels.firstIndex(of: choice.effort) ?? 0
                HStack(spacing: 8) {
                    TrackSlider(value: Double(at) / Double(levels.count - 1), stops: levels.count, dark: dark,
                                name: "Reasoning", words: Self.label(choice.effort)) { place in
                        let level = levels[Int((place * Double(levels.count - 1)).rounded())]
                        if level != choice.effort { var next = choice; next.effort = level; save(next) }
                    }
                    Text(Self.label(choice.effort)).font(.system(size: 12, weight: .medium)).foregroundStyle(tone.title)
                        .lineLimit(1).minimumScaleFactor(0.75).frame(width: 60, alignment: .trailing)
                }
            } else if !choice.effort.isEmpty {
                Text(Self.label(choice.effort)).font(.system(size: 12, weight: .medium)).foregroundStyle(tone.title).frame(maxWidth: .infinity, minHeight: 22, alignment: .trailing)
            }
            if let model, let own = model.window {
                let size = choice.window == 0 ? own : choice.window
                HStack(spacing: 8) {
                    if let range = model.windowRange {
                        TrackSlider(value: Self.place(size, in: range), dark: dark,
                                    name: "Context window", words: contextLabel(size, model)) { place in
                            let picked = Self.window(at: place, in: range, own: own)
                            if picked != size { var next = choice; next.window = picked; save(next) }
                        }
                    } else {
                        Spacer(minLength: 0)
                    }
                    context(size, model, tone).frame(width: 60, alignment: .trailing)
                }
            }
        }
    }

    /// Where a window size sits on its slider, 0...1.
    static func place(_ size: Int, in range: ClosedRange<Int>) -> Double {
        min(1, max(0, Double(size - range.lowerBound) / Double(max(range.upperBound - range.lowerBound, 1))))
    }

    /// The window size at a slider place: whole 8K steps, the ends exact, and the model's own
    /// size caught when the knob is near it.
    static func window(at place: Double, in range: ClosedRange<Int>, own: Int) -> Int {
        let raw = Double(range.lowerBound) + min(1, max(0, place)) * Double(range.upperBound - range.lowerBound)
        if abs(raw - Double(own)) < 6000 { return own }
        let major = Int((raw / 100_000).rounded()) * 100_000
        if range.contains(major), abs(raw - Double(major)) <= 4000 { return major }
        return min(range.upperBound, max(range.lowerBound, Int((raw / 8000).rounded()) * 8000))
    }

    // MARK: C. Grain — one family with the task cards.

    private func grain(_ choice: HarnessChoice, _ info: HarnessInfo?, _ current: HarnessModel?) -> some View {
        // On the board the card stands against it: dark on the white board, light on the black.
        let tone = node == .dark ? Tone.dark : Tone(), ink = CardInk(surface: node)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if plain {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(tone.title)
                        .lineLimit(1).truncationMode(.middle).help(title)
                } else {
                    AgentCardHeading(mark: boardAgent?.mark ?? AgentMark.pinwheel, name: title) { icon in
                        if let desk, let boardAgent {
                            AgentIconButton(desk: desk, id: boardAgent.id, name: boardAgent.name, icon: icon)
                        } else { icon }
                    } label: { name in
                        name.foregroundStyle(tone.title)
                            .lineLimit(1)
                            .minimumScaleFactor(14.0 / 16.0)
                            .allowsTightening(true)
                            .truncationMode(.tail)
                            .help(title)
                            .accessibilityValue(boardAgent == nil ? "" : busyAgent ? "Discussing" : "Idle")
                    }
                }
                Spacer(minLength: 0)
                if boardAgent?.isConsilium == true {
                    Image(systemName:"person.2.fill").font(.system(size:14)).foregroundStyle(ink.quiet)
                        .accessibilityLabel("Consilium")
                } else {
                    harnessMenu(choice) {
                        HStack(spacing: 4) {
                            Text(choice.label).font(.system(size: 12)).foregroundStyle(ink.quiet)
                                .lineLimit(1).minimumScaleFactor(0.83)
                            HarnessLogo(kind: choice.harness, size: 18)
                        }
                    }.fixedSize()
                }
            }
            if let agent = boardAgent, agent.isConsilium {
                VStack(spacing: 4) {
                    seat(.leader, "Leader", member: agent.member, agent: agent, ink: ink)
                    seat(.colleagues, "Model \(colleagueIndex + 2)", member: agent.colleagues[colleagueIndex], agent: agent, ink: ink)
                }.padding(.top, 6)
            } else {
                modelChip(choice, info, current).padding(.top, 6)
            }
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment:.bottom, spacing:6) {
                if let agent = boardAgent, agent.isConsilium {
                    if let status = discussionStatus ?? (agent.role == .agent ? "Reply only" : nil) {
                        Text(status).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ink.quiet).lineLimit(2).frame(minHeight: 28)
                    }
                    Spacer(minLength: 0)
                } else if let desk, let agent = boardAgent, agent.rights.orchestration,
                          let turn = desk.conversations[agent.id], let status = desk.researchStatus(agent.id) {
                    AgentProgress(label: status, started: turn.startedAt, ink: ink, orchestrator: turn, compact: true)
                } else if boardAgent?.compactFace == true && current?.window == nil && current?.speeds.isEmpty != false {
                    if let levels = current?.efforts, !levels.isEmpty {
                        ExplorerReasoning(effort:Binding(get:{ choice.effort },set:{ value in
                            var next = choice
                            next.effort = value
                            save(next)
                        }), ink:ink, levels:levels).disabled(busyAgent || levels.count < 2)
                    }
                    Spacer(minLength:0)
                } else {
                    chips(choice,current,tone,ink).disabled(busyAgent)
                }
                if let desk, let agent = boardAgent, agent.role != .agent {
                    CheckButton(node: agent, desk: desk, ink: ink)
                } else if !plain { chatButton(tone,ink) }
            }
        }
        .padding(12)
        .background {
            if let agent = boardAgent {
                AgentGrain(palette: agent.cardPalette, surface: node, seed: BoardTask.seed(for: agent.id),
                           amount: busyAgent ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.94), value: busyAgent)
            } else {
                GrainWindow(phase: .working, palette: TaskPalette(primary:(0.72,0.76,0.86),secondary:(0.95,0.82,0.62)),
                            surface: node, calmHeight: 62, calmBottom: 46, seed: 0.37)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, node == .dark ? .dark : .light)
    }

    private var colleagueIndex: Int {
        guard let boardAgent, boardAgent.colleagues.indices.contains(selectedColleague) else { return 0 }
        return selectedColleague
    }

    /// Keep a fixed card footprint. The second row selects any non-leader model.
    private func seat(_ kind: Picking, _ title: String, member: SupportMember?, agent: WorkflowNode, ink: CardInk) -> some View {
        let others = agent.participants.filter { $0.id != member?.id }
        let grouped = kind == .colleagues && agent.colleagues.count > 1
        let choice = member?.choice ?? HarnessChoice()
        let current = harnesses.info(for: choice)?.models.first { $0.id == choice.model }
        return picker(kind) {
            HStack(spacing: 5) {
                Text(grouped ? "Others" : title).foregroundStyle(ink.body).frame(minWidth: 44, alignment: .leading)
                HarnessLogo(kind: choice.harness, size: 14)
                Text(member?.name ?? "Choose model").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if choice.usesAPI { Text("API").fontWeight(.semibold) }
                if grouped { Text("+\(agent.colleagues.count - 1)").fontWeight(.semibold) }
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(ink.title)
            .padding(.horizontal, 8).frame(height: 26)
        } list: {
            VStack(spacing: 0) {
                HStack {
                    if grouped {
                        Picker("Model", selection: Binding(get: { colleagueIndex }, set: { selectedColleague = $0 })) {
                            ForEach(Array(agent.colleagues.enumerated()), id: \.offset) { index, model in
                                Text(model.name + (model.paid ? " · API" : "")).tag(index)
                            }
                        }.labelsHidden().neutralFocus().accessibilityLabel("Participant")
                    } else { Text(title).font(.headline) }
                    Spacer()
                    if current?.speeds.isEmpty == false { speedButton(choice, current, .dark) }
                }
                .padding(.top, 10)
                sliders(choice, current, .dark, dark: true)
                SupportPicker(harnesses: harnesses, selected: Set([member?.id].compactMap { $0 }),
                              initialAPI: choice.usesAPI, excluding: others) { harness, model in
                    var next = choice
                    next.harness = harness
                    next.model = model.id
                    save(next)
                    picking = nil
                }.id(member?.id)
            }
            .frame(width: 252).padding(.horizontal, 10)
        }
        .help(grouped ? agent.colleagues.map(\.name).joined(separator: "\n") : title + " · " + choice.label + " · " + (member?.name ?? "Choose model"))
    }

    // MARK: On a task card — the same controls, for the task's worker.

    private func controls(_ choice: HarnessChoice, _ info: HarnessInfo?, _ current: HarnessModel?, _ surface: CardSurface) -> some View {
        let tone = surface == .dark ? Tone.dark : Tone(), ink = CardInk(surface: surface)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                harnessMenu(choice) {
                    HStack(spacing: 6) {
                        HarnessLogo(kind: choice.harness, size: 18)
                        Text(choice.label).font(.system(size: 12)).foregroundStyle(ink.quiet)
                    }
                }
                modelChip(choice, info, current)
                Spacer(minLength: 0)
            }
            .disabled(busyAgent)
            chips(choice, current, tone, ink)
                .disabled(busyAgent)
                .overlay(alignment: .trailing) { if let trailing { trailing.transition(.opacity) } }
        }
    }

    // MARK: Chips — three icons that open under the pointer.

    enum Chip { case effort, window, speed }
    static let chipGround = Color(white: 0.11).opacity(0.86)
    @Environment(\.nodeSurface) private var node
    private var light: Bool { (strip ?? node) == .light }
    /// The plate under a chip: dark on dark cards and on the grain, pale on a light card.
    private var ground: Color { light ? Color(white: 0.985).opacity(0.94) : Self.chipGround }

    /// The icons never shift. The worker has room below its row, the orchestrator above it.
    private func chips(_ choice: HarnessChoice, _ model: HarnessModel?, _ tone: Tone, _ ink: CardInk) -> some View {
        let levels = model?.efforts ?? [], at = levels.firstIndex(of: choice.effort) ?? 0
        let up = strip == nil
        return HStack(spacing: 6) {
            if levels.count > 1 {
                parameterChip(.effort, "Reasoning: \(Self.label(choice.effort))", ink) { step in
                    var next = choice
                    next.effort = levels[min(levels.count - 1, max(0, at + step))]
                    if next != choice { save(next) }
                } icon: {
                    Image(systemName: "cellularbars", variableValue: Double(at + 1) / Double(levels.count))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(tone.title)
                }
            }
            if let model, let own = model.window {
                let size = choice.window == 0 ? own : choice.window
                parameterChip(.window, contextLabel(size, model), ink) { step in
                    guard let range = model.windowRange else { return }
                    var next = choice
                    next.window = min(range.upperBound, max(range.lowerBound, size + step * 8000))
                    if next.window != size { save(next) }
                } icon: {
                    ring(size, tone)
                }
            }
            if model?.speeds.isEmpty == false { speedButton(choice, model, tone, ink: ink) }
            Spacer(minLength: 0)
        }
        .overlay(alignment: up ? .bottomLeading : .topLeading) {
            if enabled, !busyAgent, let open, open != .speed {
                HStack(spacing: 8) {
                    if open == .effort, levels.count > 1 {
                        let label = Self.label(choice.effort)
                        TrackSlider(value: Double(at) / Double(levels.count - 1), stops: levels.count, dark: !light,
                                    name: "Reasoning", words: label, began: { sliding = true }, ended: settle) { place in
                            let level = levels[Int((place * Double(levels.count - 1)).rounded())]
                            if level != choice.effort { var next = choice; next.effort = level; save(next) }
                        }
                        value(label, tone).frame(width: 68, alignment: .trailing)
                    } else if open == .window, let model, let own = model.window {
                        let size = choice.window == 0 ? own : choice.window
                        if let range = model.windowRange {
                            TrackSlider(value: Self.place(size, in: range), dark: !light,
                                        name: "Context window", words: contextLabel(size, model), began: { sliding = true }, ended: settle) { place in
                                let picked = Self.window(at: place, in: range, own: own)
                                if picked != size { var next = choice; next.window = picked; save(next) }
                            }
                        } else {
                            value("Context", tone)
                            Spacer(minLength: 0)
                        }
                        contextReading(size, tone).help(contextLabel(size, model))
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: boardAgent.map { $0.cardSize.width - 24 }, height: 34)
                .background(ground, in: .rect(cornerRadius: 9))
                .shadow(color: .black.opacity(light ? 0.12 : 0.32), radius: 5, y: 2)
                .padding(up ? .bottom : .top, 5)
                .contentShape(Rectangle())
                .onHover { inside in
                    inPanel = inside
                    if !inside { closeIfAway() }
                }
                .offset(y: up ? -30 : 30)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: open != nil)
        .onChange(of: enabled && !busyAgent) { if !enabled || busyAgent { resetChips() } }
        .onChange(of: choice.model) { resetChips() }
        .onDisappear { resetChips() }
    }

    private func value(_ text: String, _ tone: Tone) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(tone.title).lineLimit(1).fixedSize()
    }

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func parameterChip(_ kind: Chip, _ words: String, _ ink: CardInk,
                               adjust: @escaping (Int) -> Void, @ViewBuilder icon: () -> some View) -> some View {
        Button { open = kind } label: { chip(kind, words, ink, icon: icon) }
            .controlStyle(ChoiceStyle(ink: ink.title, radius: 9), radius: 9)
            .accessibilityLabel(words)
            .onMoveCommand { direction in
                guard enabled, !busyAgent else { return }
                open = kind
                adjust(direction == .left || direction == .down ? -1 : 1)
            }
            .onKeyPress(.escape) {
                guard open == kind else { return .ignored }
                resetChips()
                return .handled
            }
    }

    private func chip(_ kind: Chip, _ words: String, _ ink: CardInk, available: Bool = true, name: String? = nil,
                      @ViewBuilder icon: () -> some View) -> some View {
        let interactive = enabled && !busyAgent && available
        let lit = interactive && open == kind
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: 0) {
            icon().frame(width: 30, height: 30)
            if lit, let name, boardAgent == nil || boardAgent?.role == .agent {
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .foregroundStyle(ink.title).padding(.trailing, 9)
            }
        }
            .background(ground, in: shape)
            .overlay { shape.fill(ink.text(lit ? 0.12 : 0)).allowsHitTesting(false) }
            .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .pointerStyle(interactive ? .link : .default)
            .onHover { inside in
                if inside, interactive {
                    under = kind
                    if !sliding { open = kind }
                } else if under == kind {
                    under = nil
                    closeIfAway()
                }
            }
            .padding(.horizontal, -3)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(words)
    }

    private func resetChips() {
        closing?.cancel()
        open = nil
        under = nil
        inPanel = false
        sliding = false
    }

    /// Keep a short bridge across the six-point gaps, even with a slow pointer.
    private func closeIfAway() {
        closing?.cancel()
        closing = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, under == nil, !inPanel, !sliding else { return }
            open = nil
        }
    }

    private func settle() {
        sliding = false
        if let under { open = under } else { closeIfAway() }
    }

    /// Opens the orchestrator's chat. Like the task cards' Chat button, it carries a scribble
    /// while a reply is typed and not sent.
    private func chatButton(_ tone: Tone, _ ink: CardInk) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let lit = enabled && (chatLit || chatPointed)
        return Button(action: openChat) {
            ZStack {
                Image(systemName: "bubble.left").font(.system(size: 13, weight: .medium))
                if unsent { Image(systemName: "scribble").font(.system(size: 6.5, weight: .heavy)).offset(y: -1.2) }
            }
            .foregroundStyle(tone.title)
            .frame(width: 30, height: 30)
            .background(lit ? ink.plate(hovered:true) : ground, in:shape)
            .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
            .scaleEffect(enabled && chatPointed && !reduceMotion ? 1.05 : 1)
            .offset(y: enabled && chatPointed && !reduceMotion ? -2 : 0)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.2), value: chatPointed)
            .contentShape(shape)
        }
        .controlStyle(ChoiceStyle(ink: ink.title, radius: 9), radius: 9)
        .pointerStyle(enabled ? .link : .default)
        .onHover { chatPointed = $0 }
        .transition(.opacity)
        .help(unsent ? "Chat · unsent reply" : "Chat")
        .accessibilityLabel("Chat with " + title + (unsent ? ", unsent reply" : ""))
    }

    private func ring(_ size: Int, _ tone: Tone) -> some View {
        let filled = min(1, Double(measured ?? 0) / Double(max(size, 1)))
        return Circle().stroke(tone.faint, lineWidth: 2)
            .overlay {
                Circle().trim(from: 0, to: filled)
                    .stroke(needsCompact(size) ? Color.orange : tone.title, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(filled > 0 ? 1 : 0)
            }
            .frame(width: 12, height: 12)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: filled)
    }

    private func contextReading(_ size: Int, _ tone: Tone) -> some View {
        let used = measured
        let compact = needsCompact(size)
        let fraction = used.map { Self.percent($0, size) }
        let detail = compact ? "Compact on send" : fraction.map { resumable ? "\($0) used" : "Last · \($0)" } ?? "No reading"
        return VStack(alignment: .trailing, spacing: 1) {
            Text((used.map(Self.tokens) ?? "—") + " / " + Self.tokens(size))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(tone.title)
            Text(detail).font(.system(size: 10, weight: .medium))
                .foregroundStyle(compact ? (light ? Color.brown : .orange) : tone.body)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        .frame(width: 82, alignment: .trailing)
    }

    // MARK: Shared controls

    /// Speed as bolts, the sign people know: an outline for standard, one for fast, two for
    /// ultrafast. A click steps to the next speed the model has.
    private func speedButton(_ choice: HarnessChoice, _ model: HarnessModel?, _ tone: Tone, ink: CardInk? = nil) -> some View {
        let speeds = model?.speeds ?? []
        let paid = choice.harness == .claude, blocked = paid && limits.claudeCredits == false
        let level = blocked ? 0 : Self.bolts(choice.speed, speeds)
        let words = Self.speedWords(choice.speed, speeds, paid: paid, credits: limits.claudeCredits)
        let icon = HStack(spacing: 0) {
            if level == 0 {
                Image(systemName: blocked ? "bolt.slash" : "bolt").foregroundStyle(tone.quiet)
            } else {
                ForEach(0..<level, id: \.self) { _ in Image(systemName: "bolt.fill").foregroundStyle(tone.title) }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .frame(minWidth: 18, minHeight: 22)
        .contentShape(Rectangle())

        return Button {
            var next = choice
            next.speed = level >= speeds.count ? "" : speeds[level].id
            save(next)
        } label: {
            if let ink {
                chip(.speed, words, ink, available: !blocked,
                     name: Self.speedName(choice.speed, speeds, paid: paid, credits: limits.claudeCredits)) { icon }
            } else {
                icon
            }
        }
        .controlStyle(SpeedStyle(compact: ink == nil), radius: ink == nil ? 5 : 9)
        .disabled(blocked || speeds.isEmpty)
        .help(words)
        .accessibilityLabel(words)
    }

    private struct SpeedStyle: ButtonStyle {
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: compact ? 5 : 9, style: .continuous)
            configuration.label
                .background(Color.primary.opacity(compact && enabled && hovered ? 0.1 : 0), in: shape)
                .opacity(!enabled ? 0.55 : configuration.isPressed ? 0.65 : 1)
                .pointerStyle(enabled ? .link : .default)
                .onHover { hovered = $0 }
        }
    }

    /// The context window's value: a ring that fills as the window does, and the window's size.
    private func context(_ size: Int, _ model: HarnessModel, _ tone: Tone) -> some View {
        let words = contextLabel(size, model)
        return HStack(spacing: 5) {
            ring(size, tone)
            Text(Self.tokens(size)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(tone.title)
        }
        .frame(minHeight: 22)
        .fixedSize()
        .help(words)
        .accessibilityElement()
        .accessibilityLabel(words)
    }

    /// 272000 → "272K", 1000000 → "1M", 1500000 → "1.5M".
    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = (Double(count) / 100_000).rounded() / 10
            return (millions == millions.rounded() ? String(Int(millions)) : String(millions)) + "M"
        }
        return count >= 1000 ? "\(Int((Double(count) / 1000).rounded()))K" : String(count)
    }

    private static func percent(_ used: Int, _ size: Int) -> String {
        if used >= size { return "100%" }
        let amount = Int((Double(used) / Double(max(1, size)) * 100).rounded())
        return used > 0 && amount == 0 ? "<1%" : "\(min(99, amount))%"
    }

    static func contextWords(used: Int?, size: Int, max: Int?) -> String {
        let fill = size <= 0 ? "unavailable" : used.map { $0 == 0 ? "empty" : "\(percent($0, size)) full" } ?? "no reading"
        let limit = max.map { $0 > size ? ", up to \(tokens($0))" : $0 == size ? ", the maximum" : "" } ?? ""
        return "Context window \(tokens(size))\(limit): \(fill)"
    }

    /// How many bolts a speed gets: 0 for standard, then its place among the model's faster tiers.
    static func bolts(_ speed: String, _ speeds: [HarnessSpeed]) -> Int {
        speeds.firstIndex { $0.id == speed }.map { $0 + 1 } ?? 0
    }

    /// `paid` is Claude Code, whose fast mode is paid from extra usage credits: the owner is told
    /// before turning it on, and told why it cannot be turned on when the account has none.
    static func speedWords(_ speed: String, _ speeds: [HarnessSpeed], paid: Bool, credits: Bool?) -> String {
        if paid, !speeds.isEmpty {
            if credits == false { return "Fast needs extra usage credits. This account has none turned on" }
            return speeds.contains { $0.id == speed } ? "Fast speed. It uses extra usage credits" : "Standard speed. Fast uses extra usage credits"
        }
        return speedWords(speed, speeds)
    }

    /// The word in the open speed chip.
    static func speedName(_ speed: String, _ speeds: [HarnessSpeed], paid: Bool, credits: Bool?) -> String {
        if paid, credits == false { return "No extra credits" }
        guard let tier = speeds.first(where: { $0.id == speed }) else { return "Standard" }
        return paid ? "\(tier.name) · extra credits" : tier.name
    }

    static func speedWords(_ speed: String, _ speeds: [HarnessSpeed]) -> String {
        guard let tier = speeds.first(where: { $0.id == speed }) else { return speeds.isEmpty ? "Standard speed only" : "Standard speed. Click for faster" }
        return tier.note.isEmpty ? "\(tier.name) speed" : "\(tier.name) speed: \(tier.note)"
    }

    private func menu(@ViewBuilder _ items: () -> some View, @ViewBuilder label: () -> some View) -> some View {
        Menu(content: items, label: label)
            .menuStyle(.button)
            .controlStyle(ChoiceStyle(), radius: 5).pointerStyle(.link)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One surface for the whole picker, including the space between the name and logo.
    private struct PickerChipStyle: ButtonStyle {
        let ink: CardInk
        let plate: Color?
        let active: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let pressed = enabled && configuration.isPressed
            let lit = enabled && (active || hovered || pressed)
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .background {
                    if let plate {
                        shape.fill(lit ? ink.plate(hovered: hovered, pressed: pressed, active: active) : plate)
                            .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
                    } else {
                        shape.fill(Color.gray.opacity(pressed ? 0.44 : enabled && hovered ? 0.26 : lit ? 0.16 : 0))
                    }
                }
                .scaleEffect(lit && !reduced ? 1.05 : 1)
                .offset(y: lit && !reduced ? -1 : 0)
                .animation(reduced ? nil : .spring(duration: 0.22, bounce: 0.2), value: lit)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
                .pointerStyle(enabled ? .link : .default)
                .onHover { hovered = $0 }
        }
    }

    private func picker(_ kind: Picking, available: Bool = true, @ViewBuilder label: () -> some View, @ViewBuilder list: @escaping () -> some View) -> some View {
        let interactive = enabled && !busyAgent && available
        let ink = CardInk(surface: strip ?? node)
        let plated = kind != .harness
        let style = PickerChipStyle(ink: ink, plate: plated ? ground : nil, active: picking == kind || showingPointed == kind)
        // Bare labels need the same hit area as their highlight without moving their neighbours.
        let x: CGFloat = plated ? 0 : 6
        let y: CGFloat = plated ? 0 : 4
        return Button {
            picking = picking == kind ? nil : kind
            guard !inChat else { return }
            harnesses.refreshStale()
            limits.refresh(connected, olderThan: 60)
            Task { await harnesses.router.refresh(olderThan: 60) }
        } label: {
            label().padding(.horizontal, x).padding(.vertical, y)
        }
        .controlStyle(style)
        .disabled(!interactive)
        .popover(isPresented: Binding(get: { picking == kind }, set: { if !$0, picking == kind { picking = nil } }), arrowEdge: .bottom) {
            list().presentationBackground(Color(white: 0.13)).environment(\.colorScheme, .dark)
        }
        .padding(.horizontal, -x).padding(.vertical, -y)
    }

    /// The harness: logos, names and each one's weekly limit, nothing else.
    private func harnessMenu(_ choice: HarnessChoice, @ViewBuilder label: () -> some View) -> some View {
        picker(.harness, label: label) {
            HarnessPicker(harnesses: harnesses, limits: limits, chosen: choice) { next in
                save(next)
                picking = nil
            }
        }
        .accessibilityLabel("Harness: \(choice.harness?.name ?? "none")")
    }

    /// All cards use the same model control. In chat it also chooses the harness and connection.
    private func modelChip(_ choice: HarnessChoice, _ info: HarnessInfo?, _ current: HarnessModel?) -> some View {
        let models = info?.models ?? []
        let name = current?.name ?? boardAgent?.member?.name ?? (inChat ? "Choose model" : "No model")
        let label = (inChat && choice.usesAPI ? "API · " : "") + name
        let tone = light ? Tone() : Tone.dark
        return picker(.model, available: inChat || !models.isEmpty) {
            HStack(spacing: 5) {
                if inChat { HarnessLogo(kind: choice.harness, size: 15) }
                Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if inChat { Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)) }
            }
            .foregroundStyle(tone.title)
            .padding(.horizontal, 9)
            .frame(height: 26)
        } list: {
            if inChat {
                SupportPicker(harnesses: harnesses, selected: [SupportFavourites.id(choice.harness ?? .codex, choice.model)],
                              initialAPI: choice.usesAPI) { kind, model in
                    var next = choice
                    next.harness = kind
                    next.model = model.id
                    save(next)
                    picking = nil
                }
            } else {
                ModelPicker(models: models, chosen: choice.model) { id in
                    var next = choice
                    next.model = id
                    save(next)
                    picking = nil
                }
            }
        }
        .accessibilityLabel("Model: \(inChat ? choice.label + ", " : "")\(name)")
    }

    private func effortMenu(_ choice: HarnessChoice, _ model: HarnessModel?, @ViewBuilder label: () -> some View) -> some View {
        menu {
            ForEach(model?.efforts ?? [], id: \.self) { level in
                pick(Self.label(level), on: level == choice.effort) { var next = choice; next.effort = level; save(next) }
            }
        } label: { label() }
        .accessibilityLabel("Reasoning: \(Self.label(choice.effort))")
    }

    private func pick(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    static func label(_ level: String) -> String {
        level == "xhigh" ? "Extra high" : level.prefix(1).uppercased() + level.dropFirst()
    }

    static func title(_ kind: HarnessKind, _ info: HarnessInfo?, checking: Bool) -> String {
        guard let info else { return checking ? "\(kind.name) — looking…" : "\(kind.name) — not checked" }
        guard info.installed else { return "\(kind.name) — not installed" }
        if info.models.isEmpty { return "\(kind.name) — no models" }
        return info.version.map { "\(kind.name) \($0)" } ?? kind.name
    }

    /// The line under the choices: where things stand with the chosen harness.
    static func status(_ info: HarnessInfo?, _ kind: HarnessKind?, checking: Bool, now: Date = Date()) -> String {
        if checking { return "Checking\(kind.map { " " + $0.name } ?? "")…" }
        guard let info, let checked = info.checked else { return "No harness found on this Mac" }
        if let problem = info.problem { return problem }
        let count = info.models.filter(\.listed).count
        let minutes = Int(now.timeIntervalSince(checked) / 60)
        let ago = minutes < 1 ? "just now" : minutes < 60 ? "\(minutes) min ago" : minutes < 1440 ? "\(minutes / 60) h ago" : "\(minutes / 1440) d ago"
        return "\(count) \(count == 1 ? "model" : "models") · checked \(ago)"
    }
}

/// A harness's logo: the icon of its own app on this Mac, so the mark is theirs and current. Where
/// the app is not installed, the first letter of its name stands in.
struct HarnessLogo: View {
    let kind: HarnessKind?
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let icon = kind.flatMap(Self.icon) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color(white: 0.5).opacity(0.25))
                    .overlay { Text(kind?.name.prefix(1) ?? "?").font(.system(size: size * 0.55, weight: .semibold)).foregroundStyle(Color(white: 0.5)) }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The apps each harness ships as.
    static func apps(_ kind: HarnessKind) -> [String] {
        switch kind {
        case .codex: ["com.openai.codex", "com.openai.chat"]
        case .claude: ["com.anthropic.claudefordesktop"]
        case .antigravity: ["com.google.antigravity"]
        }
    }

    private static var cache: [HarnessKind: NSImage] = [:]

    static func icon(_ kind: HarnessKind) -> NSImage? {
        if let icon = cache[kind] { return icon }
        guard let app = apps(kind).lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        cache[kind] = icon
        return icon
    }
}

/// A pill slider: a tall track, the filled part in blue, and a white knob that sits inside the
/// track. With `stops` it moves between that many places and shows them as dots. `caption` is
/// the value, shown in a small plate above the knob, so the slider's length never depends on it.
struct TrackSlider: View {
    /// 0...1.
    let value: Double
    var stops = 0
    let dark: Bool
    let name: String, words: String
    var caption: String?
    var began: () -> Void = {}
    var ended: () -> Void = {}
    let set: (Double) -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @GestureState private var dragging = false
    @FocusState private var focused: Bool

    private var step: Double { stops > 1 ? 1 / Double(stops - 1) : 0.02 }

    /// Where the caption's left edge goes: centred on the knob, kept within the slider plus a
    /// small overhang on either side.
    static func captionLeft(center: CGFloat, width: CGFloat, slider: CGFloat, overhang: CGFloat = 6) -> CGFloat {
        max(min(center - width / 2, slider + overhang - width), -overhang)
    }

    var body: some View {
        let active = enabled && focused
        let held = enabled && dragging
        let lit = enabled && hovered
        // Change both parts of the track so focus is visible even at either end.
        let fill = active ? Color(red: 0.43, green: 0.37, blue: 0.98) : Color.focusTint
        let ink = dark ? Color.white : Color.black
        let shade = held ? 0.26 : lit ? 0.12 : 0
        GeometryReader { box in
            let knob: CGFloat = 16, track: CGFloat = 14, run = max(box.size.width - knob, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(active ? Color.focusTint.opacity(0.35) : ink.opacity(0.14)).frame(height: track)
                Capsule().fill(fill).frame(width: run * value + knob - 1, height: track)
                Capsule().fill(ink.opacity(shade)).frame(height: track)
                if stops > 1 {
                    ForEach(0..<stops, id: \.self) { stop in
                        let place = Double(stop) / Double(stops - 1)
                        Circle().fill(place <= value ? Color.white.opacity(0.65) : ink.opacity(0.42))
                            .frame(width: 3, height: 3).offset(x: knob / 2 - 1.5 + run * place)
                    }
                }
                Circle().fill(held ? Color(white: 0.84) : .white).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.5)
                    .offset(x: run * value)
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                // The value rides above the knob, but never past the slider's ends by more than
                // a few points: a long word at the last stop stays inside the card.
                Color.clear.frame(width: box.size.width, height: 0).overlay(alignment: .bottomLeading) {
                    // Not inside an `if`: a conditional view loses its alignment guide.
                    Group {
                        Text(caption ?? "").font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(dark ? Color.white : Color(white: 0.12))
                            .padding(.horizontal, 7).frame(height: 20)
                            .background(dark ? Color(white: 0.2) : .white, in: .rect(cornerRadius: 6, style: .continuous))
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                            .fixedSize()
                            .allowsHitTesting(false)
                            .offset(y: -3)
                            .opacity(caption == nil ? 0 : 1)
                    }
                    .alignmentGuide(.leading) { size in
                        -Self.captionLeft(center: knob / 2 + run * value, width: size.width, slider: box.size.width)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag in
                    guard enabled else { return }
                    began()
                    var place = min(1, max(0, (drag.location.x - knob / 2) / run))
                    if stops > 1 { place = (place * Double(stops - 1)).rounded() / Double(stops - 1) }
                    set(place)
                }.onEnded { _ in ended() })
            .animation(stops > 1 ? .easeOut(duration: 0.12) : nil, value: value)
        }
        .frame(height: 22)
        .onHover { hovered = $0 }
        .focusable(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard enabled else { return }
            switch direction {
            case .left, .down: set(max(0, value - step))
            case .right, .up: set(min(1, value + step))
            @unknown default: break
            }
        }
        .opacity(enabled ? 1 : 0.45)
        .pointerStyle(.default)
        .help("\(name): \(words)")
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: set), in: 0...1, step: step) { Text(name) }
                .accessibilityValue(words)
        }
    }
}

/// One row of a picker: what it is, a check when chosen, a soft highlight under the pointer.
struct PickRow<Label: View>: View {
    let on: Bool
    var enabled = true
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 8)
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.92)).opacity(on ? 1 : 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .controlStyle(ChoiceStyle(ink: .white))
        .disabled(!enabled)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Filtering is local to this popover. Only choosing a row changes the agent.
private struct ConnectionTabs: View {
    let harnesses: Harnesses
    @Binding var api: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 2) {
                ForEach([false, true], id: \.self) { useAPI in
                    Button { api = useAPI } label: {
                        Text(useAPI ? "API" : "Subscription").frame(maxWidth: .infinity)
                    }
                    .controlStyle(ConnectionButton(selected: api == useAPI), radius: 6)
                    .accessibilityAddTraits(api == useAPI ? .isSelected : [])
                }
            }
            .padding(2).background(.white.opacity(0.08), in: .rect(cornerRadius: 8))
            if api {
                let router = harnesses.router
                let status = !router.hasKey ? "Add a key in Settings" :
                    harnesses.native[.claude]?.installed != true ? "Install Claude Code" : router.summary
                Text("OpenRouter · " + status).font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 3)
            }
        }
        .padding(.horizontal, 9).padding(.top, 9)
        .task(id: api) {
            if api { await harnesses.router.refresh(olderThan: 60, forAgent: true) }
        }
    }
}

struct HarnessPicker: View {
    let harnesses: Harnesses
    let limits: WeeklyLimits
    let chosen: HarnessChoice
    let pick: (HarnessChoice) -> Void
    @State private var api: Bool

    init(harnesses: Harnesses, limits: WeeklyLimits, chosen: HarnessChoice, pick: @escaping (HarnessChoice) -> Void) {
        self.harnesses = harnesses
        self.limits = limits
        self.chosen = chosen
        self.pick = pick
        _api = State(initialValue: chosen.usesAPI)
    }

    var body: some View {
        let catalog = harnesses.catalog(api: api)
        VStack(spacing: 4) {
            ConnectionTabs(harnesses: harnesses, api: $api)
            VStack(spacing: 2) {
                ForEach(api ? [HarnessKind.claude] : HarnessKind.allCases) { kind in
                    let selected = kind == chosen.harness && api == chosen.usesAPI
                    let models = catalog[kind]?.models ?? []
                    PickRow(on: selected, enabled: !models.isEmpty, action: {
                        let model = models.first(where: \.listed) ?? models.first
                        guard let model else { return }
                        pick(selected && models.contains(where: { $0.id == chosen.model }) ? chosen :
                             HarnessChoice(harness: kind, model: model.id))
                    }) {
                        HStack(alignment: .top, spacing: 10) {
                            HarnessLogo(kind: kind, size: 24).fixedSize()
                            VStack(alignment: .leading, spacing: 5) {
                                Text(kind.name).font(.system(size: 13, weight: .medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                if !api && !models.isEmpty { WeeklyBars(limits: limits.limits[kind]) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        }.foregroundStyle(.white.opacity(0.96))
                    }
                    .accessibilityLabel(kind.name + (api ? " via OpenRouter" : " subscription"))
                }
            }.padding(6)
        }.frame(width: 304)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: api) { if !api { limits.refresh(harnesses.subscriptionKinds(), olderThan: 60) } }
    }
}

/// Choosing the model: the harness's own list; its older models open under "More".
struct ModelPicker: View {
    let models: [HarnessModel]
    let chosen: String
    let pick: (String) -> Void
    @State private var more: Bool

    init(models: [HarnessModel], chosen: String, more: Bool? = nil, pick: @escaping (String) -> Void) {
        self.models = models
        self.chosen = chosen
        self.pick = pick
        // Open already when the chosen model is one of the older ones.
        _more = State(initialValue: more ?? models.contains { $0.id == chosen && !$0.listed })
    }

    var body: some View {
        let older = models.filter { !$0.listed }
        let rows = models.count - older.count + (older.isEmpty ? 0 : 1 + (more ? older.count : 0))
        ScrollView {
            VStack(spacing: 2) {
                ForEach(models.filter(\.listed)) { row($0) }
                if !older.isEmpty {
                    PickRow(on: false, action: { withAnimation(.easeOut(duration: 0.16)) { more.toggle() } }) {
                        HStack(spacing: 6) {
                            Text("More").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).rotationEffect(.degrees(more ? 90 : 0))
                        }
                    }
                    if more { ForEach(older) { row($0) } }
                }
            }
            .padding(6)
        }
        .scrollIndicators(.never)
        .frame(width: 216, height: min(CGFloat(rows) * 32 + 10, 336))
    }

    private func row(_ model: HarnessModel) -> some View {
        PickRow(on: model.id == chosen, action: { pick(model.id) }) {
            Text(model.name).font(.system(size: 13, weight: model.id == chosen ? .medium : .regular)).foregroundStyle(.white.opacity(0.94)).lineLimit(1)
        }
    }
}

/// The models every project starts from, one choice per kind of node. A project's own choice
/// replaces them for that project once anything is picked on its card.
enum NodeDefaults {
    static let orchestrator = "defaults.orchestrator"
    static let task = "defaults.task"

    /// The choice stored under a key, as stored: not yet fitted to what the harnesses offer.
    static func choice(_ key: String, store: UserDefaults = .standard) -> HarnessChoice {
        HarnessChoice(harness: HarnessKind(rawValue: store.string(forKey: key + ".harness") ?? ""), model: store.string(forKey: key + ".model") ?? "",
                      effort: store.string(forKey: key + ".effort") ?? "", speed: store.string(forKey: key + ".speed") ?? "",
                      window: store.integer(forKey: key + ".window"))
    }

    /// "Codex · GPT-6.3-Astra" for the choice under a key, or under `inherit` while that key has
    /// none: a node's default as a new task shows it, or a task's own worker.
    static func name(_ key: String, inherit: String? = nil, harnesses: Harnesses, store: UserDefaults = .standard) -> String {
        let own = choice(key, store: store)
        let choice = harnesses.fit(own.harness == nil ? choice(inherit ?? key, store: store) : own)
        let model = harnesses.info(for: choice)?.models.first { $0.id == choice.model }?.name
        return [choice.harness == nil ? nil : choice.label, model].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Settings: the default model of each kind of node, on the same card the board uses.
struct SettingsPanel: View {
    var harnesses: Harnesses = .shared
    var limits: WeeklyLimits = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Default models").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.96))
                Text("Choose the suggested model for each new agent or task.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                card("Agent", NodeDefaults.orchestrator)
                card("Task", NodeDefaults.task)
            }
            Divider()
            ConnectionSettings(harnesses: harnesses)
        }
        .padding(16)
        .frame(width: 524)
    }

    private func card(_ title: String, _ key: String) -> some View {
        var card = OrchestratorCard(key: key, harnesses: harnesses, limits: limits)
        card.title = title
        card.plain = true
        return card.frame(width: 240, height: 150)
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14)) }
    }
}

/// The support models the owner has starred, kept as one stored line: "codex/gpt-6.3-astra",
/// one per line, in the order they were starred.
enum SupportFavourites {
    static let key = "supports.favourites"

    static func id(_ kind: HarnessKind, _ model: String) -> String { kind.rawValue + "/" + model }
    static func list(_ stored: String) -> [String] { stored.split(separator: "\n").map(String.init) }

    /// Stars the model, or takes its star away.
    static func toggled(_ id: String, in stored: String) -> String {
        var all = list(stored)
        if let index = all.firstIndex(of: id) { all.remove(at: index) } else if !id.isEmpty, !id.contains("\n") { all.append(id) }
        return all.joined(separator: "\n")
    }
}

/// Models already assigned to other participants stay visible but unavailable.
struct SupportPicker: View {
    let harnesses: Harnesses
    /// Shows the stars as if this row were under the pointer, for a still picture.
    var showing: String?
    var selected: Set<String>
    let excluding: [SupportMember]
    let pick: (HarnessKind, HarnessModel) -> Void
    @State private var api: Bool

    init(harnesses: Harnesses, showing: String? = nil, selected: Set<String> = [],
         initialAPI: Bool = false, excluding: [SupportMember] = [],
         pick: @escaping (HarnessKind, HarnessModel) -> Void) {
        self.harnesses = harnesses
        self.showing = showing
        self.selected = selected
        self.excluding = excluding
        self.pick = pick
        _api = State(initialValue: initialAPI)
    }
    @AppStorage(SupportFavourites.key) private var stored = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private struct Entry: Identifiable {
        let kind: HarnessKind
        let model: HarnessModel
        var id: String { SupportFavourites.id(kind, model.id) }
    }

    var body: some View {
        let catalog = harnesses.catalog(api: api)
        let usable = HarnessKind.allCases.filter {
            catalog[$0]?.models.contains(where: \.listed) == true
        }
        let all = usable.flatMap { kind in (catalog[kind]?.models ?? []).filter(\.listed).map { Entry(kind: kind, model: $0) } }
        let starred = SupportFavourites.list(stored).compactMap { id in all.first { $0.id == id } }
        let rows = all.count + usable.count + (starred.isEmpty ? 0 : starred.count + 1)
        VStack(spacing: 3) {
            ConnectionTabs(harnesses: harnesses, api: $api)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if usable.isEmpty && !api {
                        Text("No harness is connected").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).padding(10)
                    }
                    if !starred.isEmpty {
                        heading(first: true) {
                            Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Self.gold).frame(width: 16)
                            Text("Favourites")
                        }
                        ForEach(starred) { row($0, logo: true) }
                    }
                    ForEach(usable) { kind in
                        heading(first: starred.isEmpty && kind == usable.first) {
                            HarnessLogo(kind: kind, size: 16)
                            Text(kind.name)
                        }
                        ForEach(all.filter { $0.kind == kind }) { row($0, logo: false) }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.never)
            .frame(height: rows == 0 ? (api ? 8 : 46) : min(CGFloat(rows) * 32 + 16, 340))
            .id(api)
        }.frame(width: 252)
    }

    static let gold = Color(red: 1, green: 0.78, blue: 0.3)

    private func heading(first: Bool, @ViewBuilder _ label: () -> some View) -> some View {
        HStack(spacing: 7) { label() }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
            .padding(.horizontal, 10).padding(.top, first ? 4 : 10).padding(.bottom, 2)
    }

    private func row(_ entry: Entry, logo: Bool) -> some View {
        let on = SupportFavourites.list(stored).contains(entry.id)
        let candidate = SupportMember(entry.kind, entry.model)
        let blocked = excluding.contains { $0.sameModel(as: candidate) }
        return PickRow(on: false, enabled: !blocked, action: { pick(entry.kind, entry.model) }) {
            HStack(spacing: 7) {
                if selected.contains(entry.id) { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
                if logo { HarnessLogo(kind: entry.kind, size: 16) }
                Text(entry.model.name).font(.system(size: 13)).foregroundStyle(.white.opacity(0.94)).lineLimit(1)
            }
        }
        .help(blocked ? "Already selected for another participant" : entry.model.name)
        .accessibilityLabel("\(entry.kind.name), \(entry.model.name)\(on ? ", favourite" : "")")
        .overlay(alignment: .trailing) {
            Star(on: on, shown: showing == entry.id) { withAnimation(reduced ? nil : .spring(duration: 0.26, bounce: 0.2)) { stored = SupportFavourites.toggled(entry.id, in: stored) } }
                .padding(.trailing, 6)
                .accessibilityLabel(on ? "Remove \(entry.model.name) from favourites" : "Add \(entry.model.name) to favourites")
        }
    }

    /// The star on a row: gold when on; otherwise faint, clearer under the pointer.
    private struct Star: View {
        let on: Bool
        let shown: Bool
        let action: () -> Void
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.isEnabled) private var enabled
        @State private var pointed = false

        var body: some View {
            let lit = enabled && (pointed || shown)
            Button(action: action) {
                Image(systemName: on ? "star.fill" : "star").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(on ? SupportPicker.gold : Color.white.opacity(lit ? 0.85 : 0.28))
                    .scaleEffect(lit && !reduced ? 1.18 : 1)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                    .animation(reduced ? nil : .spring(duration: 0.2, bounce: 0.3), value: lit)
            }
            .controlStyle(ChoiceStyle(ink: .white))
            .pointerStyle(.link)
            .onHover { pointed = $0 }
            .help(on ? "Remove from favourites" : "Add to favourites")
        }
    }
}

struct AgentIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.24 : hovered ? 0.15 : 0), in:.rect(cornerRadius:7))
            .contentShape(Rectangle()).pointerStyle(enabled ? .link : .default)
            .onHover { hovered = $0 }.opacity(enabled ? 1 : 0.7)
    }
}
