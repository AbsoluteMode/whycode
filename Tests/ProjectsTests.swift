import Foundation

@main
struct ProjectsTests {
    @MainActor static func main() throws {
        let suite = "whycodeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let first = root.appendingPathComponent("Personal/SampleApp", isDirectory: true)
        let second = root.appendingPathComponent("Team’s Projects/SampleApp", isDirectory: true)
        let link = root.appendingPathComponent("Shortcut", isDirectory: true)
        let file = root.appendingPathComponent("README.md")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        try files.createDirectory(at: first, withIntermediateDirectories: true)
        try files.createDirectory(at: second, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: first)
        try Data().write(to: file)

        let projects = Projects(defaults: defaults)
        precondition(projects.folders.isEmpty && projects.current == nil)
        try projects.open(first)
        let original = projects.current!
        precondition(projects.title(for: original) == "SampleApp")
        try projects.open(second)
        let other = projects.current!
        precondition(other != original)
        precondition(projects.title(for: original) != projects.title(for: other))
        try projects.open(first)
        try projects.open(link)
        precondition(projects.folders == [original, other] && projects.current == original)

        let restored = Projects(defaults: defaults)
        precondition(restored.folders == projects.folders && restored.current == original)
        try restored.open(other)
        precondition(Projects(defaults: defaults).current == other)
        let third = root.appendingPathComponent("whycode", isDirectory: true)
        try files.createDirectory(at: third, withIntermediateDirectories: true)
        try restored.open(third)
        let newest = restored.current!
        precondition(restored.folders == [original, other, newest])
        precondition(Projects(defaults: defaults).current == newest)
        restored.cycle(by: 1)
        precondition(restored.current == original)
        restored.cycle(by: -1)
        precondition(restored.current == newest)
        restored.select(other)
        precondition(restored.folders == [original, other, newest])
        restored.close(other)
        precondition(restored.current == newest)
        restored.close(original)
        precondition(restored.current == newest && restored.folders == [newest])
        restored.close(newest)
        restored.cycle(by: 1)
        let empty = Projects(defaults: defaults)
        precondition(empty.current == nil && empty.folders.isEmpty)
        precondition(files.fileExists(atPath: third.path))
        try restored.open(first)
        try restored.open(second)
        try restored.open(third)
        restored.close(restored.current!)
        precondition(restored.current == other)
        try files.removeItem(at: first)
        for missing in [original, file] {
            do {
                try restored.open(missing)
                fatalError("Expected an unavailable folder")
            } catch {
                precondition(restored.current == other && restored.folders == projects.folders)
            }
        }
        print("Projects passed: add, duplicate, symlink, same name, switch, restore, cycle, close, reopen, missing folder, file")
    }
}
