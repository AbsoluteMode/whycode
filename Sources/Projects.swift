import Foundation
import Observation

@MainActor @Observable
final class Projects {
    private let defaults: UserDefaults
    private(set) var folders: [URL]
    private(set) var current: URL?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let paths = defaults.stringArray(forKey: "projectFolders") ?? []
        let saved = defaults.string(forKey: "currentProject")
        let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.folders = folders
        self.current = folders.first { $0.path == saved } ?? folders.first
    }

    func open(_ url: URL) throws {
        let folder = url.standardizedFileURL.resolvingSymlinksInPath()
        let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey, .canonicalPathKey])
        guard info.isDirectory == true, info.isReadable == true else {
            throw CocoaError(.fileReadNoPermission)
        }
        let project = URL(fileURLWithPath: info.canonicalPath ?? folder.path, isDirectory: true)
        if !folders.contains(project) {
            folders.append(project)
            defaults.set(folders.map(\.path), forKey: "projectFolders")
        }
        select(project)
    }

    func select(_ folder: URL) {
        guard folders.contains(folder) else { return }
        current = folder
        defaults.set(folder.path, forKey: "currentProject")
    }

    func close(_ folder: URL) {
        guard let index = folders.firstIndex(of: folder) else { return }
        folders.remove(at: index)
        defaults.set(folders.map(\.path), forKey: "projectFolders")
        guard current == folder else { return }
        if folders.isEmpty {
            current = nil
            defaults.removeObject(forKey: "currentProject")
        } else {
            select(folders[min(index, folders.count - 1)])
        }
    }

    func cycle(by step: Int) {
        guard let current, let index = folders.firstIndex(of: current) else { return }
        select(folders[(index + step + folders.count) % folders.count])
    }

    func title(for folder: URL) -> String {
        if folders.contains(where: { $0 != folder && $0.lastPathComponent == folder.lastPathComponent }) {
            return (folder.path as NSString).abbreviatingWithTildeInPath
        }
        return folder.lastPathComponent
    }
}
