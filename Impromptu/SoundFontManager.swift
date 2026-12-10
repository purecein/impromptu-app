import Foundation
import Observation

struct SoundFontPreset: Equatable, Sendable {
    let bank: Int
    let program: Int
    let name: String
}

struct StudioSoundFont: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable { case builtin, folder }

    let id: String
    let displayName: String
    let path: URL?
    let presets: [SoundFontPreset]
    let fileSize: Int?
    var source: Source { path == nil ? .builtin : .folder }

    init(id: String, displayName: String, path: URL?, presets: [SoundFontPreset], fileSize: Int? = nil) {
        self.id = id
        self.displayName = displayName
        self.path = path
        self.presets = presets
        self.fileSize = fileSize
    }

    var isGMLayout: Bool {
        Set(presets.lazy.filter { $0.bank == 0 }.map(\.program)).count == 128
    }

    static let dlsID = "builtin:dls"
    static let dls = Self(id: dlsID, displayName: String(localized: "templates.soundfont.dls"),
                          path: nil, presets: InstrumentList.all.map {
        SoundFontPreset(bank: 0, program: $0.id, name: $0.name)
    })
}

@MainActor
@Observable
final class SoundFontManager {
    private(set) var fonts: [StudioSoundFont] = [.dls]
    private(set) var unreadableFileCount = 0
    private(set) var folder: URL
    private(set) var isFolderMissing = false
    private(set) var isScanning = false

    private static let folderKey = "soundFontFolder"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let defaultFolder: URL
    @ObservationIgnored private var unreadableFiles: [URL] = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored var onScanCompleted: (() -> Void)?

    init(defaults: UserDefaults = .standard, defaultFolder: URL? = nil) {
        self.defaults = defaults
        let directory = defaultFolder ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Impromptu/SoundFonts", isDirectory: true)
        self.defaultFolder = directory
        self.folder = Self.configuredFolder(in: defaults) ?? directory
    }

    @discardableResult
    func changeFolder(to url: URL) -> Task<Void, Never> {
        defaults.set(url.path, forKey: Self.folderKey)
        return rescan()
    }

    private static func configuredFolder(in defaults: UserDefaults) -> URL? {
        guard let path = defaults.string(forKey: folderKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @discardableResult
    func rescan() -> Task<Void, Never> {
        scanTask?.cancel()
        let directory = Self.configuredFolder(in: defaults) ?? defaultFolder
        let createDefault = directory.standardizedFileURL.path == defaultFolder.standardizedFileURL.path
        if folder != directory {
            folder = directory
            isFolderMissing = false
        }
        isScanning = true
        let task = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                Self.scan(directory, createDefault: createDefault)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            fonts = [.dls] + result.fonts
            unreadableFiles = result.unreadable
            unreadableFileCount = result.unreadable.count
            isFolderMissing = result.folderMissing
            scanTask = nil
            isScanning = false
            onScanCompleted?()
        }
        scanTask = task
        return task
    }

    func resolve(_ requested: PresetRef) -> ResolvedSoundFontPreset {
        SoundFontPresetResolver.resolve(requested, fonts: fonts, unreadableFiles: unreadableFiles)
    }

    func waitForScan() async {
        while let task = scanTask, !Task.isCancelled {
            await task.value
        }
    }

    private nonisolated static func scan(_ directory: URL, createDefault: Bool)
        -> (fonts: [StudioSoundFont], unreadable: [URL], folderMissing: Bool)
    {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        if !files.fileExists(atPath: directory.path, isDirectory: &isDirectory),
           createDefault, !Task.isCancelled {
            try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard files.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return ([], [], true)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        let entries = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        var fonts: [StudioSoundFont] = []
        var unreadable: [URL] = []
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where url.pathExtension.lowercased() == "sf2" {
            guard !Task.isCancelled else { break }
            let id = url.deletingPathExtension().lastPathComponent
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isDirectory == true { continue }
                guard values.isRegularFile == true else {
                    unreadable.append(url)
                    continue
                }
                let parsed = try SF2PresetParser.parse(url: url)
                try Task.checkCancellation()
                let presets = parsed.sorted {
                    ($0.bank, $0.program) < ($1.bank, $1.program)
                }
                fonts.append(StudioSoundFont(id: id, displayName: id, path: url, presets: presets,
                                             fileSize: values.fileSize))
            } catch is CancellationError {
                break
            } catch {
                unreadable.append(url)
            }
        }
        return (fonts, unreadable, false)
    }
}
