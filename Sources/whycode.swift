import SwiftUI

@main
struct DesktopApp: App {
    @NSApplicationDelegateAdaptor(UpdateLifecycle.self) private var lifecycle
    @State private var projects = Projects()

    var body: some Scene {
        Window("whycode", id: "canvas") {
            CanvasView(projects: projects)
                .frame(minWidth: 320, minHeight: 240)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.disabled)
        .defaultSize(width: 1144, height: 760)
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Previous Tab") { projects.cycle(by: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                    .disabled(projects.folders.count < 2)
                Button("Next Tab") { projects.cycle(by: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                    .disabled(projects.folders.count < 2)
            }
        }
    }
}

private struct CanvasView: View {
    let projects: Projects
    @State private var desks = OpenTaskDesks()
    @State private var canvases = OpenCanvases()
    private let updates = AppUpdates.shared
    @State private var centerRequest = 0
    @State private var choosing = false
    @State private var actualSizeRequest = 0
    @State private var adding = false
    @State private var notRepository: URL?
    @State private var failedFolder: URL?
    @State private var drafts: [URL?: BoardDraft] = [:]

    var body: some View {
        let desk = desks.desk(for: projects.current)
        VStack(spacing: 0) {
            header(desk: desk)
            ProjectBoard(project: projects.current, centerRequest: centerRequest, draft: draft(for: projects.current),
                         desk: desk, actualSizeRequest: actualSizeRequest, canvas: canvases.store(for: projects.current))
                .id(projects.current)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    if !updates.retiring { desks.keep([], quitting: true) }
                }
                .onChange(of: projects.folders) {
                    desks.keep(projects.folders)
                    canvases.keep(projects.folders)
                    drafts = drafts.filter { folder, _ in folder.map(projects.folders.contains) ?? true }
                }
        }
        .ignoresSafeArea()
        .onAppear {
            updates.activate = { [desks] candidate in try updates.restart(candidate,desks:desks) }
            for project in projects.folders {
                let root = OrchestratorRun.journal(for:project)
                let file = root.appendingPathComponent("workflow.json")
                guard (try? FileManager.default.contentsOfDirectory(atPath:root.path))?.contains(where: { $0.hasPrefix("live-") }) == true
                        || TaskDesk.hasWorkerRuns(file) else { continue }
                let board = desks.desk(for:project)
                if board.workflowURL == nil {
                    let canvas = canvases.store(for: project)
                    canvas.bindDiscussions(to: board)
                    canvas.bindHandoff(to: board)
                    canvas.open(root)
                    board.explorer.board = board
                    board.explorer.catalog = .shared
                    board.openWorkflow(file)
                    board.restoreSupport(root.appendingPathComponent("support.json"))
                }
            }
        }
        .overlay(alignment:.top) {
            if let error = updates.failure {
                Button { updates.retry() } label: {
                    Label("Retry whycode update", systemImage:"arrow.clockwise").padding(8)
                }.controlStyle(ProjectButtonStyle()).help(error)
                    .background(.regularMaterial,in:.rect(cornerRadius:10)).padding(.top,46)
            } else if let status = updates.progress {
                Text(status).font(.callout).padding(8).background(.regularMaterial,in:Capsule()).padding(.top,46)
                    .allowsHitTesting(false)
            }
        }
        .alert("Couldn’t Open Folder", isPresented: Binding(
            get: { failedFolder != nil },
            set: { if !$0 { failedFolder = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text("Make sure the folder exists and you have permission to read it.\n\(failedFolder?.path ?? "")")
        }
        .alert("Not a Git Repository", isPresented: Binding(
            get: { notRepository != nil },
            set: { if !$0 { notRepository = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text("A project has to be a git repository, because its tasks work in worktrees. Choose a repository, or make a new private one from the plus.\n\(notRepository?.path ?? "")")
        }
    }

    // One canvas menu at the right keeps the header to a single row at any window width.
    private func header(desk: TaskDesk) -> some View {
        HStack(spacing: 4) {
            projectControls
                .padding(.leading, 86)
            BoardMenu(project: projects.current, desk: desk, canvas: canvases.store(for: projects.current),
                      center: { centerRequest += 1 }, actualSize: { actualSizeRequest += 1 })
                .id(projects.current)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color.paper(0.20))
        .disabled(choosing)
        .padding(.trailing, 10)
        .frame(height: 40)
        .background(Color.paper(1).gesture(WindowDragGesture()))
    }

    private var projectControls: some View {
        HStack(spacing: 4) {
            if !projects.folders.isEmpty {
                ProjectTabs(projects: projects)
            }
            Button { adding.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").fontWeight(.medium)
                    if projects.current == nil {
                        Text("Add Project")
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .controlStyle(ProjectButtonStyle())
            .fixedSize()
            .accessibilityLabel("Add Project")
            .keyboardShortcut("o")
            .help("Add Project (⌘O)")
            // A project is a git repository: one chosen on this Mac, or a new private one.
            .popover(isPresented: $adding, arrowEdge: .bottom) {
                AddProject(home: projects.current?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser,
                           choose: { adding = false; chooseFolder() }, opened: { adding = false; open($0) })
                    .presentationBackground(Color(white: 0.13)).environment(\.colorScheme, .dark)
            }

            Spacer(minLength: 4)
        }
    }

    private func draft(for project: URL?) -> Binding<BoardDraft> {
        Binding(get: { drafts[project] ?? BoardDraft() }, set: { drafts[project] = $0 })
    }

    private func chooseFolder() {
        guard !choosing, let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Repository"
        panel.message = "Choose a folder that is a git repository."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        choosing = true
        panel.beginSheetModal(for: window) { response in
            choosing = false
            guard response == .OK, let url = panel.url else { return }
            // Tasks work in worktrees, so a project has to be a repository: its top folder is opened.
            Task {
                if let root = await Task.detached(operation: { Repository.root(of: url) }).value { open(root) } else { notRepository = url }
            }
        }
    }

    private func open(_ folder: URL) {
        do { try projects.open(folder) }
        catch { failedFolder = folder }
    }
}

struct ProjectButtonStyle: ButtonStyle {
    var restOpacity = 0.04
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.15 : hovered ? 0.09 : restOpacity),
                        in: .rect(cornerRadius: 8))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}
