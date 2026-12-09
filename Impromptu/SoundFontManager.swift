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
    var source: Source { path == nil ? .builtin : .folder }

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

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let defaultFolder: URL
    @ObservationIgnored private var unreadableFiles: [URL] = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored var onScanCompleted: (() -> Void)?

    init(defaults: UserDefaults = .standard, defaultFolder: URL? = nil) {
        self.defaults = defaults
        self.defaultFolder = defaultFolder ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Impromptu/SoundFonts", isDirectory: true)
    }

    var folder: URL {
        configuredFolder ?? defaultFolder
    }

    private var configuredFolder: URL? {
        guard let path = defaults.string(forKey: "soundFontFolder"), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @discardableResult
    func rescan() -> Task<Void, Never> {
        scanTask?.cancel()
        let configured = configuredFolder
        let directory = configured ?? defaultFolder
        let createDefault = configured == nil || directory.standardizedFileURL == defaultFolder.standardizedFileURL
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
            scanTask = nil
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
        -> (fonts: [StudioSoundFont], unreadable: [URL])
    {
        let files = FileManager.default
        if createDefault {
            try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey]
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
                fonts.append(StudioSoundFont(id: id, displayName: id, path: url, presets: presets))
            } catch is CancellationError {
                break
            } catch {
                unreadable.append(url)
            }
        }
        return (fonts, unreadable)
    }
}
