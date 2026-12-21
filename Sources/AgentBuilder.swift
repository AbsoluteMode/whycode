import SwiftUI

enum NodeTemplate: String, Hashable, CaseIterable {
    case custom = "New Node", orchestrator = "Orchestrator", explorer = "Explorer", review = "Review", report = "Report"
    case service = "Service Node"
    // Older callers open this template from the trigger panel.
    static let triggerCreator = Self.service
    var isService: Bool { self == .service }
    var symbol: String {
        switch self {
        case .custom: "slider.horizontal.3"
        case .orchestrator: "point.3.connected.trianglepath.dotted"
        case .explorer: "magnifyingglass"
        case .review: "checkmark.shield"
        case .report: "doc.text"
        case .service: "wrench.and.screwdriver"
        }
    }

    func availableName(in desk: TaskDesk) -> String {
        var name = self == .custom ? "" : rawValue
        var number = 1
        while !name.isEmpty && desk.nodes.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            number += 1
            name = rawValue + " \(number)"
        }
        return name
    }

    func make(_ desk: TaskDesk, member: SupportMember?) -> WorkflowNode {
        let id = UUID().uuidString
        var policy = AgentPolicy()
        var tools = [BoardTool]()
        if self == .orchestrator { policy.orchestration = true; policy.createTask = true; policy.link = .send }
        if self == .explorer { tools = [.recall]; policy.link = .reply }
        if isService { policy.link = .reply }
        let name = availableName(in: desk)
        let role: WorkflowNode.Role = self == .review ? .review : self == .report ? .report : .agent
        return WorkflowNode(id:id, mark:desk.freeMark(for:id), name:name, role:role, member:member,
                            tools:tools, policy:role == .agent ? policy : nil, explorerFace:self == .explorer,
                            serviceNode:isService ? true : nil)
    }
}

extension WorkflowNode {
    var editTitle: String {
        if service != nil { return "Edit service node" }
        return role == .agent ? "Edit agent" : "Edit check"
    }
}

// A service request describes a new node, never a serialised WorkflowNode.
// The board supplies identity, placement, permissions and exact local model routes.
struct NodeCreation {
    private struct Request: Decodable {
        let kind, name: String
        let prompt: String?
        let skills: [String]?
        let models: [[String: String]]?
        let link: String?
    }

    enum Problem: String, LocalizedError {
        case invalid = "Invalid node request. No node was created."
        case name = "Choose a unique, single-line node name of up to 80 characters."
        case prompt = "Review and Report need a prompt."
        case model = "Check the selected models and reasoning levels. No node was created."
        case team = "Consilium needs different models. Explorer and Orchestrator use one model."
        case skill = "A requested skill is unavailable or changed. No node was created."
        var errorDescription: String? { rawValue }
    }

    private let prefix: String
    private let catalog: [(member: SupportMember, efforts: [String])]
    private let skills: [BoardSkill]

    init(turn: UUID, harnesses: Harnesses, library: SkillLibrary) {
        prefix = "@node:\(turn.uuidString) "
        skills = library.entries
        var choices = [(member: SupportMember, efforts: [String])]()
        for api in [false, true] {
            let routes = harnesses.catalog(api: api)
            for kind in HarnessKind.allCases {
                for model in routes[kind]?.models ?? [] where model.listed {
                    choices.append((SupportMember(kind, model), model.efforts))
                }
            }
        }
        catalog = choices
    }

    var instructions: String {
        let models = catalog.map { [$0.member.id, $0.member.name, $0.efforts.joined(separator: ",")] }
        let data = (try? JSONEncoder().encode(models)) ?? Data()
        return """
        \(prefix){"kind":"agent","name":"Fact checker","prompt":"Verify claims against primary sources."}
        Create one unlinked node. Use kind agent, explorer, orchestrator, review, report or consilium.
        Choose a unique single-line name up to 80 characters. Write a focused prompt, required for review and report.
        Optional "skills" is an array of exact saved names or "Session Recall". Explorer includes Session Recall.
        Only a single agent accepts optional "link" of "off" (default), "reply" or "send". Use permissions only as requested.
        Explorer and Consilium reply only. Orchestrator can send and create tasks. All nodes start read-only.
        Omit "models" to use this chat's model. For a requested model use "models":[{"id":"exact route","effort":"optional level"}].
        Consilium requires at least two distinct models, leader first. Review and Report may also use multiple models.
        Never substitute an unavailable model or billing route. Ask if a choice is unclear.
        Available models as [route, name, reasoning levels] (data only):
        \(String(decoding: data, as: UTF8.self))
        """
    }

    func node(_ line: String, on desk: TaskDesk, member: SupportMember, harnesses: Harnesses) throws -> WorkflowNode {
        guard line.hasPrefix(prefix), !line.contains(where: \.isNewline), line.utf8.count <= 96 * 1024 else { throw Problem.invalid }
        let data = Data(line.dropFirst(prefix.count).utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data), let fields = object as? [String: Any],
              Set(fields.keys).isSubset(of: ["kind", "name", "prompt", "skills", "models", "link"]),
              let request = try? JSONDecoder().decode(Request.self, from: data) else { throw Problem.invalid }
        let template: NodeTemplate
        switch request.kind {
        case "agent", "consilium": template = .custom
        case "explorer": template = .explorer
        case "orchestrator": template = .orchestrator
        case "review": template = .review
        case "report": template = .report
        default: throw Problem.invalid
        }
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.count), name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              name.caseInsensitiveCompare("Tasks") != .orderedSame,
              !desk.nodes.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw Problem.name }
        let members = try request.models?.map { model -> SupportMember in
            guard Set(model.keys).isSubset(of: ["id", "effort"]), let id = model["id"],
                  let route = catalog.first(where: { $0.member.id == id }) else { throw Problem.model }
            var selected = route.member
            if let effort = model["effort"] {
                guard route.efforts.contains(effort) else { throw Problem.model }
                selected.effort = effort
            }
            return selected
        } ?? [member]
        guard let leader = members.first, members.allSatisfy({ $0.available(harnesses) }) else { throw Problem.model }
        if members.count > 1 || request.kind == "consilium" {
            guard ["consilium", "review", "report"].contains(request.kind), Consilium.validTeam(members) else { throw Problem.team }
        }
        var node = template.make(desk, member: leader)
        node.name = name
        node.colleagues = Array(members.dropFirst())
        node.instruction = (request.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if node.role != .agent && node.instruction.isEmpty { throw Problem.prompt }
        if let link = request.link {
            guard request.kind == "agent" else { throw Problem.invalid }
            switch link {
            case "off": node.policy?.link = .off
            case "reply": node.policy?.link = .reply
            case "send": node.policy?.link = .send
            default: throw Problem.invalid
            }
        }
        for title in request.skills ?? [] {
            let tool: BoardTool
            if let builtIn = BoardTool.available.first(where: { $0.rawValue == title }) { tool = builtIn }
            else if let skill = skills.first(where: { $0.name == title }), desk.support.skills.skill(skill.tool) == skill {
                tool = skill.tool
            } else { throw Problem.skill }
            if !node.tools.contains(tool) { node.tools.append(tool) }
        }
        return node.constrained
    }
}

struct BuilderButton: ButtonStyle {
    enum Kind { case plain, tile, glass, primary, danger }
    var kind: Kind = .plain
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled
        let lit = hovered && enabled
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let accent = Color.builderBlue(scheme)
        let ink: Color = kind == .glass ? .white : kind == .primary ? (scheme == .dark ? .black : .white) :
            kind == .danger && lit ? .red : selected ? accent : .primary
        let color: Color = kind == .glass ? .white : selected ? accent : .primary
        let alpha: Double = kind == .primary ? (pressed ? 0.68 : lit ? 0.81 : 0.96) :
            pressed ? 0.26 : lit ? (selected ? 0.18 : 0.115) : selected ? 0.095 : kind == .tile ? 0.043 : kind == .glass ? 0.065 : 0
        configuration.label
            .foregroundStyle(ink)
            .scaleEffect(pressed && !reduced ? 0.98 : 1)
            .background(shape.fill(color.opacity(alpha)))
            .overlay {
                shape.strokeBorder(Color.primary.opacity(kind == .glass ? 0.14 : kind == .tile ? 0.08 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.36)
            .pointerStyle(enabled ? .link : .default)
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration:0.11), value:lit)
            .animation(reduced ? nil : .easeOut(duration:0.09), value:pressed)
    }
}

extension Color {
    static func builderBlue(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red:0.57,green:0.76,blue:1) : Color(red:0.10,green:0.29,blue:0.71)
    }
    static func builderNote(_ scheme: ColorScheme) -> Color {
        Color(white: scheme == .dark ? 0.76 : 0.34)
    }
}

struct NodePromptEditor: View {
    @Binding var text: String
    @Binding var promptFocused: Bool
    let mark: Int
    let name: String
    let label: String
    @State private var promptHeight: CGFloat = 84
    @State private var fullPrompt = false
    @State private var sheetFocused = false

    var body: some View {
        VStack(spacing: 0) {
            promptField(expanded: false)
                .frame(height: min(max(promptHeight, 84), 164))
                .padding([.top, .horizontal], 10)
            HStack {
                Spacer()
                Button {
                    promptFocused = false
                    fullPrompt = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .medium)).frame(width: 30, height: 26)
                }.controlStyle(BuilderButton())
                    .help("Expand prompt").accessibilityLabel("Expand prompt")
            }.padding(3)
        }
        .fieldBorder(focused: promptFocused, radius: 10)
        .background(.primary.opacity(0.027), in: .rect(cornerRadius: 10))
        .sheet(isPresented: $fullPrompt, onDismiss: { promptFocused = true }) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    AgentMarkView(number: mark, size: 22)
                    Text("Prompt").font(.headline)
                    if !name.isEmpty { Text(name).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                    Button { fullPrompt = false } label: {
                        Text("Done").fontWeight(.medium).padding(.horizontal, 14).frame(height: 30)
                    }.controlStyle(BuilderButton(kind: .primary)).keyboardShortcut(.return, modifiers: .command)
                }.padding(.horizontal, 20).padding(.vertical, 14)
                Divider()
                promptField(expanded: true).padding(10)
                    .fieldBorder(focused: sheetFocused, radius: 10, edge: .clear).padding(12)
            }
            .frame(minWidth: 560, idealWidth: 660, minHeight: 300, idealHeight: 460)
            .background(Color(nsColor: .windowBackgroundColor))
            .onAppear { sheetFocused = true }
            .onExitCommand { fullPrompt = false }
        }
    }

    private func promptField(expanded: Bool) -> some View {
        return MessageEditor(text: $text, focused: expanded ? $sheetFocused : $promptFocused,
                             height: expanded ? .constant(0) : $promptHeight, label: "Prompt")
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(label).font(.system(size: 14)).foregroundStyle(.secondary)
                        .padding(.top, 3).allowsHitTesting(false)
                }
            }
    }
}

struct NodePalette: View {
    let desk: TaskDesk
    let harnesses: Harnesses
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let others = desk.agents.filter { $0.service == nil }
        Button { desk.support.panel = .compose(.custom) } label: {
            option("plus", NodeTemplate.custom.rawValue, "Single or Consilium")
        }.controlStyle(BuilderButton(kind:.tile))
        VStack(alignment:.leading,spacing:4) {
            heading("Agents")
            Button { desk.support.panel = .worker } label: {
                option("hammer", "Worker", "Project prompt")
            }.controlStyle(BuilderButton())
            preset(.orchestrator, "Create tasks")
            preset(.explorer, "Reply only")
            Button { desk.openServiceNode(harnesses, reduceMotion: reduced) } label: {
                option(NodeTemplate.service.symbol, desk.serviceNode?.name ?? NodeTemplate.service.rawValue,
                       "Nodes, triggers & skills", mark: desk.serviceNode?.mark)
            }.controlStyle(BuilderButton())
                .disabled(desk.workflowURL == nil || desk.live.publishing)
        }
        if !others.isEmpty {
            Divider()
            VStack(alignment:.leading,spacing:4) {
                heading("On canvas")
                ForEach(others) { node in
                    Button { desk.support.panel = .configure(node.id) } label: {
                        option("",node.name,node.role.rawValue,mark:node.mark)
                    }.controlStyle(BuilderButton())
                }
            }
        }
    }

    private func preset(_ kind: NodeTemplate, _ hint: String) -> some View {
        Button { desk.support.panel = .compose(kind) } label: {
            option(kind.symbol, kind.rawValue, hint)
        }.controlStyle(BuilderButton())
    }

    private func heading(_ title:String) -> some View {
        Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.builderNote(scheme)).padding(.leading,10)
    }
    private func option(_ icon:String,_ title:String,_ hint:String,mark:Int? = nil) -> some View {
        HStack(spacing:10) {
            if let mark { AgentMarkView(number:mark,size:20) }
            else { Image(systemName:icon).font(.system(size:15,weight:.medium)).frame(width:20).foregroundStyle(Color.builderBlue(scheme)) }
            let label = Text(title).font(.system(size:13,weight:.medium)).lineLimit(1)
            let detail = Text(hint).font(.system(size:12)).foregroundStyle(Color.builderNote(scheme)).lineLimit(1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { label; Spacer(minLength: 2); detail }
                VStack(alignment: .leading, spacing: 2) { label; detail }
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
        }.padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:40)
    }
}

// One moving selection for exclusive choices. A separate checkmark for each independent capability.
private struct BuilderChoice: View {
    let title: String
    let options: [String]
    let selection: String
    let select: (String) -> Void
    @Namespace private var track
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing:2) {
            ForEach(options,id:\.self) { option in
                Button { select(option) } label: {
                    Text(option).font(.system(size:12, weight:selection == option ? .semibold : .medium))
                        .multilineTextAlignment(.center).fixedSize(horizontal:false, vertical:true)
                        .padding(.horizontal,2).frame(maxWidth:.infinity,minHeight:28)
                }.controlStyle(BuilderButton())
                .background {
                    if selection == option {
                        RoundedRectangle(cornerRadius:7).fill(Color(white:scheme == .dark ? 0.34 : 1))
                            .shadow(color:.black.opacity(0.13),radius:1.5,y:1)
                            .matchedGeometryEffect(id:"selection",in:track)
                    }
                }
                .accessibilityLabel(title + ", " + option)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(3).background(.primary.opacity(0.075),in:.rect(cornerRadius:10))
        .animation(reduced ? nil : .easeInOut(duration:0.18), value:selection)
    }
}

struct AgentBuilder: View {
    let desk: TaskDesk
    let harnesses: Harnesses
    let editing: Bool
    let compact: Bool
    let short: Bool
    @State private var draft: WorkflowNode
    @State private var policy: AgentPolicy
    @State private var adding = false
    @State private var picking: Int?
    @State private var collective: Bool
    private let newNode: Bool
    private let modeAvailable: Bool
    private let originalConsilium: Bool
    @State private var choosingPreset = false
    @State private var namingPreset = false
    @State private var presetName = ""
    @State private var presetError: String?
    @FocusState private var presetFocused: Bool
    @State private var marking = false
    @State private var confirmDelete = false
    @State private var serviceContentHeight: CGFloat?
    @State private var promptFocused = false
    @State private var custom: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private enum Field { case name }
    @FocusState private var focus: Field?

    init(desk:TaskDesk, harnesses:Harnesses, template: NodeTemplate, existing:WorkflowNode? = nil, compact:Bool = false, short:Bool = false) {
        self.short = short
        self.compact = compact
        self.desk = desk
        self.harnesses = harnesses
        editing = existing != nil
        newNode = existing == nil && template == .custom
        var node = existing ?? template.make(desk, member: desk.defaultAgentMember(harnesses, for: template))
        if existing == nil, template.isService { node.message = desk.triggers.creatorDraft }
        originalConsilium = node.isConsilium
        modeAvailable = node.service == nil && !node.isExplorer && !node.rights.orchestration
        _collective = State(initialValue: node.isConsilium)
        _draft = State(initialValue: node)
        _policy = State(initialValue: node.rights)
        _custom = State(initialValue: !node.instruction.isEmpty)
    }

    private var agent: Bool { draft.role == .agent }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        desk.nodes.contains { $0.id != draft.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
    private var busy: Bool { desk.agentOccupied(draft.id) || desk.nodes.first(where: { $0.id == draft.id })?.busy == true }
    private var note: Color { .builderNote(scheme) }
    private var serviceDefault: SupportMember? {
        guard draft.service != nil else { return nil }
        return desk.defaultAgentMember(harnesses, for: .service)
    }

    private var invalid: String? {
        if busy { return "Wait for the current run to finish." }
        if name.isEmpty { return newNode ? "Enter a node name" : agent ? "Enter an agent name" : "Enter a check name" }
        if duplicate { return "Name already in use" }
        if draft.service != nil, draft.member == nil {
            return harnesses.busy.contains(.codex) ? "Loading GPT-6.3-Astra…" : "GPT-6.3-Astra unavailable"
        }
        guard let member = draft.member else { return harnesses.busy.isEmpty ? "Choose a model" : "Loading models…" }
        if !member.available(harnesses) {
            if draft.service != nil {
                if harnesses.busy.contains(member.kind) { return "Loading models…" }
                if let model = harnesses.info(for: member.choice)?.models.first(where: { $0.id == member.model }),
                   !model.efforts.isEmpty { return "Choose a reasoning level" }
            }
            return "Model unavailable"
        }
        if collective {
            guard draft.isConsilium else { return "Choose a second model" }
            if !Consilium.validTeam(draft.participants) { return "Choose different models" }
            if let missing = draft.colleagues.first(where: { !$0.available(harnesses) }) { return "\(missing.name) unavailable" }
        }
        if !agent && draft.instruction.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return "Add a prompt" }
        return nil
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:11) {
                if modeAvailable {
                    BuilderChoice(title:"Mode", options:["Single", "Consilium"], selection:collective ? "Consilium" : "Single") { choice in
                        collective = choice == "Consilium"
                    }.disabled(busy || policy.orchestration)
                }
                if collective { presetControls.disabled(busy || desk.live.publishing) }
                identity.disabled(busy)
                if !collective { reasoning($draft.member, title:"Reasoning").disabled(busy) }
                if collective {
                    Text("Models work independently. The leader compares all reports and sends one answer.")
                        .font(.system(size:12)).foregroundStyle(note).fixedSize(horizontal:false, vertical:true)
                    if draft.isConsilium && draft.usesPaidModel {
                        Text(apiSummary(draft)).font(.system(size:12, weight:.medium))
                            .fixedSize(horizontal:false, vertical:true)
                    }
                }
                if !agent {
                    Text(draft.role == .review ? "Verdict, evidence and required changes. Approval required before Done." : "Findings and evidence. Optional for acceptance.")
                        .font(.system(size:12)).foregroundStyle(note)
                    instructions
                }
                if draft.service != nil {
                    Text("Create nodes, propose triggers, and write or edit skills in one chat. You confirm triggers and review skills before saving. The model sees skill names and the skill you edit.")
                        .font(.system(size:12)).foregroundStyle(note).fixedSize(horizontal:false, vertical:true)
                } else {
                    Divider()
                    abilities
                    if agent && !collective { Divider(); permissions }
                }
            }
            .padding(.horizontal,16).padding(.vertical,short ? 5 : 14)
            .frame(maxWidth:.infinity,alignment:.leading)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                if draft.service != nil { serviceContentHeight = height }
            }
        }
        .frame(maxHeight: serviceContentHeight)
        .scrollBounceBehavior(.basedOnSize)
        .onAppear {
            if draft.name.isEmpty { focus = .name }
            if draft.service != nil { desk.triggers.creatorDraft = nil }
            if draft.service != nil, (draft.member?.kind ?? .codex) == .codex,
               serviceDefault == nil, draft.member?.available(harnesses) != true {
                harnesses.refresh(.codex)
            }
        }
        .onChange(of: serviceDefault, initial: true) { _, astra in
            // The catalog can arrive after the editor opens or after a manual selection.
            guard let astra else { return }
            if draft.member == nil {
                draft.member = astra
            } else if draft.member?.id == astra.id, draft.member?.effort.isEmpty == true {
                draft.member?.effort = astra.effort
            }
        }
        Divider()
        if draft.service != nil, let invalid {
            Text(invalid).font(.system(size: 11.5, weight: .medium)).foregroundStyle(duplicate ? .red : note)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, short ? 5 : 10)
        }
        actions
    }

    private var presetControls: some View {
        let active = desk.activePreset(for: draft)
        return HStack(spacing: 6) {
            Button { choosingPreset = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bookmark")
                    Text(active?.name ?? "Choose preset").lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }.padding(.horizontal, 9).frame(height: 32)
            }
            .controlStyle(BuilderButton(kind: .tile))
            .accessibilityLabel("Choose preset").accessibilityValue(active?.name ?? "Custom")
            .help(active?.name ?? "Choose a saved Consilium for this project")
            .disabled(desk.consiliumPresets.isEmpty)
            .popover(isPresented: $choosingPreset) {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(desk.consiliumPresets) { preset in
                            Button {
                                guard !busy else { return }
                                preset.apply(to: &draft)
                                custom = !draft.instruction.isEmpty
                                choosingPreset = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(preset.name).fontWeight(.medium)
                                        Text(([preset.leader] + preset.colleagues).map(\.name).joined(separator: " + "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }.lineLimit(1)
                                    Spacer()
                                    if active?.id == preset.id { Image(systemName: "checkmark") }
                                }.padding(.horizontal, 9).frame(height: 48)
                            }.controlStyle(BuilderButton(selected: active?.id == preset.id))
                        }
                    }.padding(6)
                }.frame(width: 282, height: min(320, CGFloat(desk.consiliumPresets.count) * 51 + 10))
            }
            Button {
                presetName = ""
                presetError = nil
                namingPreset = true
            } label: {
                Text("Save preset").fixedSize().padding(.horizontal, 8).frame(height: 32)
            }.controlStyle(BuilderButton(kind: .tile))
                .disabled(!draft.isConsilium || !draft.available(harnesses) || desk.workflowURL == nil)
                .popover(isPresented: $namingPreset) { presetEditor }
        }
    }

    private var presetEditor: some View {
        let problem = desk.presetProblem(presetName)
        return VStack(alignment: .leading, spacing: 9) {
            Text("Save preset").font(.headline)
            Text("Reuse all models, reasoning, prompt and skills in this project.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Preset name", text: $presetName)
                .textFieldStyle(.plain).focused($presetFocused)
                .padding(8).fieldBorder(focused: presetFocused, radius: 7)
                .onAppear { presetFocused = true }
            if let error = presetError ?? (presetName.isEmpty ? nil : problem) {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { namingPreset = false }
                    .controlStyle(SupportStyle(bare: true)).keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard !busy, let preset = desk.savePreset(presetName, from: draft) else {
                        presetError = desk.saveError ?? "Couldn’t save this preset."
                        return
                    }
                    draft.consiliumPresetID = preset.id
                    namingPreset = false
                }
                .controlStyle(SupportStyle(strong: true)).keyboardShortcut(.defaultAction)
                .disabled(busy || problem != nil)
            }
        }.padding(14).frame(width: 272)
    }

    private var identity: some View {
        VStack(spacing:9) {
            HStack(spacing:7) {
                Button { marking.toggle() } label: {
                    AgentMarkView(number:draft.mark,size:29).frame(width:38,height:38)
                        .id(draft.mark).transition(reduced ? .opacity : .scale(scale:0.82).combined(with:.opacity))
                }.controlStyle(BuilderButton(kind:.glass))
                    .accessibilityLabel("Choose icon").help("Choose an unused icon")
                    .popover(isPresented:$marking) { marks }
                if draft.service != nil {
                    Text(name).font(.system(size:19,weight:.semibold)).lineLimit(1)
                        .frame(maxWidth:.infinity,alignment:.leading)
                } else {
                    TextField(newNode ? "Node name" : agent ? "Agent name" : "Check name",text:$draft.name)
                        .font(.system(size:19,weight:.semibold)).textFieldStyle(.plain)
                        .focused($focus,equals:.name)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal,7).frame(height:38)
                        .padding(.trailing,24)
                        .overlay(alignment:.trailing) {
                            Image(systemName:"pencil").font(.system(size:14,weight:.medium))
                                .foregroundStyle(.white.opacity(0.85)).padding(.trailing,9).allowsHitTesting(false)
                        }
                        .fieldBorder(focused: focus == .name, radius: 8, ink: .white, edge: .clear)
                        .background(Color.red.opacity(duplicate ? 0.22 : 0), in: .rect(cornerRadius: 8))
                        .contentShape(Rectangle()).onTapGesture { focus = .name }
                        .help(name.isEmpty ? "Name" : name)
                }
            }
            if collective {
                seat(0, title:"Leader", member:$draft.member)
                ForEach(0..<max(1, draft.colleagues.count), id: \.self) { index in
                    Divider()
                    seat(index + 1, title:"Model \(index + 2)", member:colleagueBinding(index))
                }
                addModel
            } else {
                model(0, member:$draft.member)
            }
        }
        .padding(11)
        .background {
            // The card's real grain, sampled once. Editing never starts a display timer.
            Canvas { context,size in
                let field = GrainField(phase:.working,size:size,time:0,seed:BoardTask.seed(for:draft.id),
                                       palette:policy.orchestration ? .indigo : .lagoon,minimumLight:0.54,
                                       pointer:CGPoint(x:size.width*0.78,y:24),pointerStrength:0.9)
                for batch in field.batches() { context.fill(batch.path,with:.color(batch.color)) }
            }
            .background(CardSurface.dark.ground)
            .overlay(Color.black.opacity(collective ? 0.45 : 0))
            .overlay(LinearGradient(colors:[.black.opacity(0.84),.black.opacity(0.76),.black.opacity(0.28)],startPoint:.leading,endPoint:.trailing))
            .overlay(LinearGradient(colors:[.clear,.black.opacity(0.12),.black.opacity(0.84)],startPoint:.top,endPoint:.bottom))
            .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius:14))
        .environment(\.colorScheme,.dark)
    }

    private var marks: some View {
        AgentIconPicker(selected: draft.mark, used: desk.occupiedMarks(except: draft.id)) { mark in
            withAnimation(reduced ? nil : .easeOut(duration: 0.17)) { draft.mark = mark }
            marking = false
        }
    }

    private func apiSummary(_ node: WorkflowNode) -> String {
        let count = node.paidCount
        return "\(count) paid API \(count == 1 ? "call" : "calls") per request"
    }

    private func colleagueBinding(_ index: Int) -> Binding<SupportMember?> {
        Binding(get: {
            let peers = draft.colleagues
            return peers.indices.contains(index) ? peers[index] : nil
        }, set: { choice in
            guard let choice, !busy else { return }
            if draft.colleagues.indices.contains(index) {
                draft.colleagues[index] = choice
            } else if index == 0 {
                draft.colleague = choice
            }
        })
    }

    private var addModel: some View {
        Button { adding = true } label: {
            Label("Add model", systemImage: "plus")
                .font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 32)
        }
        .controlStyle(BuilderButton(kind: .tile))
        .disabled(draft.member == nil || !draft.isConsilium)
        .popover(isPresented: $adding) {
            SupportPicker(harnesses: harnesses, excluding: draft.participants) { kind, model in
                let choice = SupportMember(kind, model)
                guard !busy, Consilium.validTeam(draft.participants + [choice]) else { return }
                draft.colleagues.append(choice)
                adding = false
            }.environment(\.colorScheme, .dark).presentationBackground(Color(white: 0.13))
        }
    }

    private func seat(_ index: Int, title: String, member: Binding<SupportMember?>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title).font(.system(size:12, weight:.semibold))
                Spacer(minLength: 0)
                if index > 0, let model = member.wrappedValue {
                    Button { draft.promote(index - 1) } label: {
                        Label("Make leader", systemImage:"arrow.up.to.line")
                            .font(.system(size:11,weight:.medium)).padding(.horizontal,7).frame(height:26)
                    }.controlStyle(BuilderButton(kind:.glass))
                        .accessibilityLabel("Make \(model.name) leader")
                        .disabled(draft.member == nil)
                    if draft.colleagues.count > 1 {
                        Button {
                            guard draft.colleagues.indices.contains(index - 1) else { return }
                            draft.colleagues.remove(at: index - 1)
                        } label: {
                            Image(systemName: "minus.circle").font(.system(size: 14)).frame(width: 28, height: 26)
                        }.controlStyle(BuilderButton(kind: .glass))
                            .accessibilityLabel("Remove \(model.name)").help("Remove \(model.name)")
                    }
                }
            }
            model(index, member:member)
            reasoning(member, title:title + " reasoning")
        }
    }

    private func model(_ seat: Int, member: Binding<SupportMember?>) -> some View {
        let selection = member.wrappedValue
        let others = collective ? draft.participants.filter { $0.id != selection?.id } : []
        return Button { picking = seat } label: {
            HStack(spacing:8) {
                if let m = selection {
                    HarnessLogo(kind:m.kind,size:16)
                    let layout = compact ? AnyLayout(VStackLayout(alignment:.leading,spacing:2)) : AnyLayout(HStackLayout(spacing:6))
                    layout {
                        Text(m.name).lineLimit(1).truncationMode(.middle)
                        if !compact { Spacer(minLength:1) }
                        Text(m.paid ? "OpenRouter API" : "Subscription")
                            .font(.system(size:11,weight:.medium)).foregroundStyle(.white.opacity(0.9)).fixedSize()
                    }
                    if compact { Spacer(minLength:0) }
                } else {
                    Image(systemName:"cpu")
                    Text("Choose harness and model")
                    Spacer()
                }
                Image(systemName:"chevron.up.chevron.down").font(.system(size:10,weight:.semibold))
            }
            .font(.system(size:13,weight:.medium)).padding(.horizontal,10).frame(minHeight:compact ? 42 : 34)
        }.controlStyle(BuilderButton(kind:.glass))
        .background(.black.opacity(0.57), in:.rect(cornerRadius:9))
        .help(selection.map { "\($0.kind.name) · \($0.name)" } ?? "Choose model")
        .popover(isPresented:Binding(get:{ picking == seat }, set:{ if !$0 && picking == seat { picking = nil } })) {
            VStack(spacing: 0) {
                if draft.service != nil, let profiles = draft.priorServices {
                    Menu {
                        ForEach(profiles) { profile in
                            if let saved = profile.member {
                                Button([profile.name, saved.choice.label, saved.name, saved.effort]
                                    .filter { !$0.isEmpty }.joined(separator: " · ")) {
                                    guard !busy, saved.available(harnesses) else { return }
                                    member.wrappedValue = saved
                                    picking = nil
                                }.disabled(!saved.available(harnesses))
                            }
                        }
                    } label: {
                        Label("Previous models", systemImage: "clock.arrow.circlepath")
                            .frame(width: 232, height: 30)
                    }
                    .menuStyle(.button).controlStyle(BuilderButton(kind: .glass)).padding(.top, 6)
                }
                SupportPicker(harnesses:harnesses, selected:Set([selection?.id].compactMap{$0}),
                              initialAPI:selection?.paid == true, excluding:others) { kind, model in
                    let choice = SupportMember(kind,model)
                    guard !busy, !others.contains(where: { $0.sameModel(as: choice) }) else { return }
                    if selection?.id != choice.id || selection?.available(harnesses) != true {
                        member.wrappedValue = choice
                    }
                    picking = nil
                }
            }.environment(\.colorScheme,.dark).presentationBackground(Color(white:0.13))
        }
    }

    @ViewBuilder private func reasoning(_ member: Binding<SupportMember?>, title: String) -> some View {
        if let m = member.wrappedValue, let model = harnesses.info(for:m.choice)?.models.first(where: { $0.id == m.model }), !model.efforts.isEmpty {
            HStack(spacing:8) {
                Label("Reasoning",systemImage:"chart.bar.fill").font(.system(size:13,weight:.medium)).fixedSize()
                if !compact, model.efforts.count > 1, let index = model.efforts.firstIndex(of:m.effort) {
                    let last = model.efforts.count - 1
                    TrackSlider(value:Double(index)/Double(last),stops:model.efforts.count,
                                dark:collective || scheme == .dark,name:title,words:OrchestratorCard.label(m.effort)) { position in
                        member.wrappedValue?.effort = model.efforts[Int((position*Double(last)).rounded())]
                    }
                    .transaction { if reduced { $0.disablesAnimations = true } }
                    .padding(.horizontal,6).frame(height:28)
                } else { Spacer(minLength:2) }
                let levelName = m.effort.isEmpty ? "Default" : OrchestratorCard.label(m.effort)
                let menu = Menu {
                    ForEach(model.efforts,id:\.self) { level in
                        Button {
                            member.wrappedValue?.effort = level
                        } label: {
                            if m.effort == level { Label(OrchestratorCard.label(level),systemImage:"checkmark") }
                            else { Text(OrchestratorCard.label(level)) }
                        }
                    }
                } label: {
                    HStack(spacing: draft.service == nil ? 4 : 5) {
                        Text(levelName)
                            .lineLimit(1).minimumScaleFactor(0.85)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 96, height: 28)
                    .background(Color.primary.opacity(draft.service == nil ? 0.06 : 0), in: .rect(cornerRadius: 6))
                }
                .menuStyle(.button).menuIndicator(.hidden)
                if draft.service != nil {
                    menu.controlStyle(BuilderButton(kind: .tile), radius: 9)
                        .accessibilityLabel(title).accessibilityValue(levelName)
                        .disabled(model.efforts.count == 1 && model.efforts.first == m.effort)
                } else {
                    menu.controlStyle(ChoiceStyle(radius: 6), radius: 6)
                }
            }.padding(.horizontal,2)
        }
    }

    private var abilities: some View {
        VStack(alignment:.leading,spacing:8) {
            if agent {
                HStack {
                    Text("Skills").font(.headline)
                    Spacer()
                    Button {
                        withAnimation(reduced ? nil : .easeInOut(duration:0.19)) { custom.toggle() }
                        focus = nil
                        promptFocused = custom
                    } label: {
                        HStack(spacing:5) {
                            Image(systemName:draft.instruction.isEmpty ? "text.alignleft" : "text.badge.checkmark")
                            Text("Prompt")
                            Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold))
                                .rotationEffect(.degrees(custom ? 180 : 0))
                        }.font(.system(size:12,weight:.medium)).padding(.horizontal,7).frame(height:28)
                    }.controlStyle(BuilderButton(selected: custom || !draft.instruction.isEmpty))
                    .accessibilityValue(custom ? "Expanded" : "Collapsed")
                }
                if custom { instructions.transition(.opacity) }
                if !collective {
                    flag("Orchestrator", NodeTemplate.orchestrator.symbol, policy.orchestration) { policy.orchestration.toggle() }
                        .help("Plan and coordinate work. Set permissions separately.")
                }
            } else if !desk.support.skills.entries.isEmpty {
                Text("Skills").font(.headline)
            }
            ForEach(desk.support.skills.entries) { skill in tool(skill.tool) }
            Text("Context").font(.headline).padding(.top,7)
            ForEach(BoardTool.available) { tool($0) }
            Text(draft.tools.contains(.recall) ? "Shares matching project history with the model." : "Only linked contacts are visible.")
                .font(.system(size:11.5)).foregroundStyle(note).fixedSize(horizontal:false, vertical:true)
        }
    }

    private var instructions: some View {
        NodePromptEditor(text: $draft.instruction, promptFocused: $promptFocused, mark: draft.mark,
                         name: name, label: agent ? "How should this agent work?" : "What should this node check?")
    }

    private func tool(_ tool: BoardTool) -> some View {
        let title = desk.support.skills.title(tool)
        return flag(title,tool.symbol,draft.tools.contains(tool)) {
            if draft.tools.contains(tool) { draft.tools.removeAll { $0 == tool } } else { draft.tools.append(tool) }
        }.help(tool.isSkill ? title : tool.hint)
    }

    private func flag(_ text:String,_ symbol:String,_ on:Bool,_ toggle:@escaping () -> Void) -> some View {
        Button(action:toggle) {
            HStack(spacing:7) {
                Image(systemName:symbol).font(.system(size:14,weight:.medium)).frame(width:17)
                Text(text).font(.system(size:12.5,weight:.medium)).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                Image(systemName:on ? "checkmark.circle.fill" : "plus")
                    .font(.system(size:on ? 14 : 11,weight:.semibold))
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                    .frame(width:15).opacity(on ? 1 : 0.65)
            }.padding(.horizontal,9).frame(maxWidth:.infinity,minHeight:36)
        }
        .controlStyle(BuilderButton(kind:.tile,selected:on))
        .accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(on ? .isSelected : [])
        .animation(reduced ? nil : .easeOut(duration:0.15),value:on)
    }

    private var permissions: some View {
        VStack(alignment:.leading,spacing:8) {
            let access = compact ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:10))
            access {
                Label("Worktree",systemImage:"folder").font(.system(size:13,weight:.medium))
                if !compact { Spacer(minLength:0) }
                BuilderChoice(title:"Worktree",options:["Read only","Read & edit"],
                              selection:policy.write ? "Read & edit" : "Read only") { policy.write = $0 == "Read & edit" }
                    .frame(maxWidth:compact ? .infinity : 212)
            }
            Label("Harness Link",systemImage:"link").font(.system(size:13,weight:.medium))
                .padding(.top,3)
            BuilderChoice(title:"Harness Link",options:AgentPolicy.Link.allCases.map(\.rawValue),
                          selection:policy.link.rawValue) { policy.link = AgentPolicy.Link(rawValue:$0) ?? .off }
            Button { policy.createTask.toggle() } label: {
                HStack {
                    Label("Create task",systemImage:"plus.square").font(.system(size:13,weight:.medium))
                    Spacer()
                    Capsule().fill(policy.createTask ? Color(red:0.13,green:0.36,blue:0.85) : Color(white:0.48))
                        .frame(width:32,height:19)
                        .overlay(alignment:policy.createTask ? .trailing : .leading) {
                            Circle().fill(.white).shadow(color:.black.opacity(0.16),radius:1,y:1).padding(2)
                        }.animation(reduced ? nil : .easeInOut(duration:0.16),value:policy.createTask)
                }.padding(.horizontal,6).frame(minHeight:33)
            }.controlStyle(BuilderButton()).padding(.horizontal,-6)
                .accessibilityValue(policy.createTask ? "Allowed" : "Denied")
                .help("Create and start a worker with project edits on request. The default task model may use API credit.")
            if policy.createTask {
                Text("Task output · Goal, changes, verified criteria, steps and files. A blocker returns a question.")
                    .font(.system(size:11.5)).foregroundStyle(note).fixedSize(horizontal:false,vertical:true)
            }
            Text("Incoming requests are read-only.")
                .font(.system(size:11.5)).foregroundStyle(note).fixedSize(horizontal:false,vertical:true)
        }
    }

    private var deleteQuestion: String {
        if draft.service != nil { return "Delete this service node and its messages?" }
        return agent ? "Delete this agent and its messages?" : "Delete this check and its reviews?"
    }

    private var actions: some View {
        HStack(spacing:6) {
            if editing {
                let deleteTitle = draft.service == nil ? "Delete node" : "Delete service node"
                Button { confirmDelete = true } label: { Image(systemName:"trash").frame(width:30,height:32) }
                    .controlStyle(BuilderButton(kind:.danger)).accessibilityLabel(deleteTitle).help(deleteTitle).disabled(busy)
                    .confirmationDialog(deleteQuestion, isPresented:$confirmDelete) {
                        Button(deleteTitle,role:.destructive) {
                            guard !busy else { return }
                            desk.deleteNode(draft.id)
                        }
                    }
            }
            Button { desk.support.panel = editing && agent ? nil : .builder(editing ? draft.id : nil) } label: {
                HStack(spacing:5) {
                    if !editing { Image(systemName:"chevron.left").font(.system(size:11,weight:.semibold)) }
                    Text(editing ? "Cancel" : "Back")
                }.padding(.horizontal,7).frame(height:32)
            }.controlStyle(BuilderButton()).keyboardShortcut(short ? .cancelAction : nil)
            Spacer(minLength:0)
            if draft.service == nil, let invalid {
                Text(invalid).font(.system(size:11.5,weight:.medium)).foregroundStyle(duplicate ? .red : note)
                    .multilineTextAlignment(.trailing).fixedSize(horizontal:false,vertical:true)
            }
            Button {
                guard invalid == nil else { return }
                draft.name = name
                if agent { draft.policy = collective ? AgentPolicy(link: .reply) : policy }
                if !collective { draft.colleagues = [] }
                desk.saveNode(draft, switchingToSingle: originalConsilium && !collective)
                if !editing, draft.service != nil, desk.serviceNode?.id == draft.id {
                    desk.toggleChat(draft.id, reduceMotion: reduced)
                }
            } label: {
                HStack(spacing:6) {
                    Image(systemName:editing ? "checkmark" : "plus").font(.system(size:12,weight:.semibold))
                    Text(editing ? "Save" : newNode || draft.service != nil ? "Create node" : agent ? "Create agent" : "Create check")
                }.font(.system(size:13,weight:.semibold)).padding(.horizontal,13).frame(height:34).fixedSize()
            }.controlStyle(BuilderButton(kind:.primary)).keyboardShortcut(.return,modifiers:.command)
                .disabled(invalid != nil).help("⌘ Return")
        }.padding(.horizontal,draft.service == nil ? 14 : 16).padding(.vertical,short ? 5 : 11)
    }
}

extension TaskDesk {
    func defaultAgentMember(_ harnesses: Harnesses, for template: NodeTemplate = .custom) -> SupportMember? {
        if template.isService {
            let catalog = harnesses.catalog(api: false)
            guard let model = catalog[.codex]?.models.first(where: { $0.id == "gpt-6.3-astra" }) else { return nil }
            var member = SupportMember(.codex, model)
            member.effort = member.choice.fitted(to: catalog).effort
            return member
        }
        let saved = NodeDefaults.choice(NodeDefaults.orchestrator, store: harnesses.store)
        let choice = harnesses.fit(saved)
        var member: SupportMember?
        if choice.matches(saved), let kind = choice.harness,
           let model = harnesses.info(for:choice)?.models.first(where: { $0.id == choice.model }) {
            member = SupportMember(kind, model)
            member?.effort = choice.effort
        }
        return member
    }

    func workerLocked(_ id: String) -> Bool {
        guard let task = task(id), !task.solo else { return true }
        // Local queued tasks can still receive instructions before their first turn.
        // The model alone is frozen on enqueue because it fixes the billing route.
        return task.answering || agentOccupied(id)
    }

    func workerModelLocked(_ id: String) -> Bool {
        workerLocked(id) || queued(id)
    }

    func setWorkerPrompt(_ text: String, for id: String) {
        guard !workerLocked(id) else { return }
        binding(id)?.wrappedValue.workerPrompt = text
    }

    func toggleAgentTool(_ tool: BoardTool, _ id:String, addOnly:Bool = false) {
        guard support.skills.contains(tool) else { return }
        guard let i = nodes.firstIndex(where:{ $0.id == id }) else {
            guard !workerLocked(id) else { return }
            support.toggle(tool,on:id,addOnly:addOnly)
            return
        }
        guard !agentOccupied(id), !nodes[i].busy, nodes[i].service == nil else { return }
        var node = nodes[i]
        if node.tools.contains(tool) {
            guard !addOnly else { return }
            node.tools.removeAll { $0 == tool }
        } else { node.tools.append(tool) }
        node.consiliumPresetID = nil
        if node.role != .agent { node.results = [:] }
        nodes[i] = node
        messageDelivery[id] = nil
        flushWorkflow()
    }

    // Only the foreground board owns appearance. Never save a snapshot of a
    // running agent over its settings, transcript, consent or queue.
    @discardableResult
    func setAgentMark(_ mark: Int, for id: String) -> Bool {
        guard !live.publishing, (1...AgentMark.count).contains(mark),
              !occupiedMarks(except: id).contains(mark) else { return false }
        if let i = nodes.firstIndex(where: { $0.id == id }) {
            if nodes[i].mark == mark { return true }
            nodes[i].mark = mark
        } else if pending?.id == id {
            pending?.mark = mark
        } else if let i = tasks.firstIndex(where: { $0.id == id }) {
            if tasks[i].shownMark == mark { return true }
            tasks[i].mark = mark
            if let i = support.records.firstIndex(where: { $0.id == id && $0.completed == nil }) {
                support.records[i].mark = mark
                support.save()
            }
        } else { return false }
        flushWorkflow()
        return true
    }
}

private struct AgentIconPicker: View {
    let selected: Int
    let used: Set<Int>
    let choose: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Choose icon").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 2), count: 10), spacing: 2) {
                ForEach(1...AgentMark.count, id: \.self) { mark in
                    let current = selected == mark
                    let taken = used.contains(mark)
                    Button { choose(mark) } label: {
                        AgentMarkView(number: mark, size: 24).frame(width: 34, height: 34)
                    }
                    .controlStyle(BuilderButton(selected: current), radius: 9)
                    .overlay(alignment: .bottomTrailing) {
                        if current {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.builderBlue(scheme), Color(nsColor: .windowBackgroundColor))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .disabled(taken)
                    .accessibilityLabel("Icon \(mark)")
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .help(taken ? "In use" : "Icon \(mark)")
                }
            }.frame(width: 358)
        }
        .padding(12)
        .foregroundStyle(.primary)
        .presentationBackground(scheme == .dark ? Color(white: 0.13) : Color(white: 0.99))
    }
}

struct AgentIconButton: View {
    let desk: TaskDesk
    let id: String
    let name: String
    let icon: CardRosette
    @State private var choosing = false

    var body: some View {
        Button { choosing.toggle() } label: { icon }
            .controlStyle(AgentIconStyle(), radius: 7)
            .disabled(desk.live.publishing)
            .help("Choose icon")
            .accessibilityLabel("Choose icon for " + name)
            .popover(isPresented: $choosing) {
                AgentIconPicker(selected: icon.mark, used: desk.occupiedMarks(except: id)) { mark in
                    if desk.setAgentMark(mark, for: id) { choosing = false }
                }
            }
    }
}

struct AgentCard: View {
    let node: WorkflowNode
    let desk: TaskDesk
    let harnesses: Harnesses
    let limits: WeeklyLimits
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    @State private var targeted = false

    var body: some View {
        let busy = node.busy || desk.agentOccupied(node.id)
        var card = OrchestratorCard(key:"agent." + node.id, harnesses:harnesses, limits:limits)
        card.title = node.name
        card.boardAgent = node
        card.lastContext = node.lastContext
        card.busyAgent = busy
        if node.isConsilium { card.discussionStatus = desk.researchStatus(node.id) ?? desk.activePreset(for: node)?.name }
        card.chatLit = desk.chat == node.id
        card.unsent = !(node.message ?? "").isEmpty || node.attachments?.isEmpty == false ||
            node.queuedMessages?.isEmpty == false || node.recoveredDrafts?.isEmpty == false
        card.editAgent = { desk.support.panel = .configure(node.id) }
        card.chooseAgent = { choice, index in
            desk.chooseNodeModel(node.id, choice: choice, harnesses: harnesses, index: index)
        }
        card.openChat = {
            desk.support.panel = nil
            desk.toggleChat(node.id, reduceMotion:reduced)
        }
        return card
            .environment(desk)
            .frame(width:node.cardSize.width,height:node.cardSize.height)
            .overlay {
                if enabled && targeted {
                    RoundedRectangle(cornerRadius: 16).fill(Color.focusTint.opacity(0.22)).allowsHitTesting(false)
                }
            }
            .dropDestination(for:String.self) { items,_ in
                guard let first = items.first else { return false }
                let taskPrefix = "whycode:task:"
                if node.role != .agent, first.hasPrefix(taskPrefix) {
                    return desk.connect(node.token, to: String(first.dropFirst(taskPrefix.count)))
                }
                guard !busy, node.service == nil, let tool = desk.support.skills.dropped(first) else { return false }
                desk.toggleAgentTool(tool,node.id,addOnly:true)
                return true
            } isTargeted: { targeted = $0 && !busy && node.service == nil }
    }
}
