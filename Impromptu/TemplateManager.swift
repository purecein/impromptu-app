import Foundation
import Observation
import OSLog
import Combine

@MainActor
@Observable
final class TemplateManager {
    enum StorageError: Error, Equatable {
        case templateNotFound(UUID)
        case cannotDeleteDefault
        case invalidTrackCount(UUID)
        case duplicateTemplateIDs
        case unreadableFile
        case editConflict(Template?)
    }

    private static let defaultTemplateKey = "defaultTemplateId"
    private static let logger = Logger(subsystem: "net.ceinfactory.app.impromptu", category: "Templates")

    private let storageURL: URL
    private let userDefaults: UserDefaults
    private var isReadOnly = false
    private let changes = PassthroughSubject<Void, Never>()

    private(set) var templates = [Template.makeDefault()]

    /// Delivered synchronously on main after the template values are published.
    var didChange: AnyPublisher<Void, Never> { changes.eraseToAnyPublisher() }

    var orderedTemplates: [Template] {
        templates.filter(\.isDefault) + templates.filter { !$0.isDefault }
    }

    init(
        storageDirectory: URL = URL.applicationSupportDirectory.appending(path: "Impromptu", directoryHint: .isDirectory),
        userDefaults: UserDefaults = .standard
    ) {
        self.storageURL = storageDirectory.appending(path: "templates.json", directoryHint: .notDirectory)
        self.userDefaults = userDefaults
        loadAll()
    }

    @discardableResult
    func loadAll() -> [Template] {
        let storedID = userDefaults.string(forKey: Self.defaultTemplateKey).flatMap(UUID.init(uuidString:))
        let stored: [Template]
        do {
            stored = try JSONDecoder().decode([Template].self, from: Data(contentsOf: storageURL))
            guard Set(stored.map(\.id)).count == stored.count else { throw StorageError.duplicateTemplateIDs }
            for template in stored { try validate(template) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return loadAndRepair([], storedID: storedID, createFile: true)
        } catch {
            isReadOnly = true
            let fallback = Template.makeDefault(id: storedID ?? getDefault().id)
            publish([fallback], defaultID: fallback.id)
            Self.logger.error("Could not read templates.json. Keeping the file untouched: \(error.localizedDescription, privacy: .private)")
            return templates
        }
        return loadAndRepair(stored, storedID: storedID)
    }

    func save(_ template: Template) throws {
        try validate(template)
        let defaultID = getDefault().id
        var updated = template
        updated.isDefault = updated.id == defaultID
        var next = templates
        if let index = next.firstIndex(where: { $0.id == updated.id }) {
            next[index] = updated
        } else {
            next.append(updated)
        }
        try commit(next, defaultID: defaultID)
    }

    func save(_ template: Template, replacing expected: Template?) throws {
        let current = templates.first { $0.id == template.id }
        guard current == expected else { throw StorageError.editConflict(current) }
        try save(template)
    }

    func delete(_ id: UUID) throws {
        let index = try index(of: id)
        guard !templates[index].isDefault else { throw StorageError.cannotDeleteDefault }
        var next = templates
        next.remove(at: index)
        try commit(next, defaultID: getDefault().id)
    }

    func setDefault(_ id: UUID) throws {
        _ = try index(of: id)
        try commit(markDefault(in: templates, id: id), defaultID: id)
    }

    func getDefault() -> Template {
        templates.first(where: \.isDefault) ?? templates[0]
    }

    @discardableResult
    func duplicate(_ id: UUID) throws -> Template {
        var copy = templates[try index(of: id)]
        copy.id = UUID()
        copy.isDefault = false
        for index in copy.tracks.indices {
            copy.tracks[index].id = UUID()
        }
        try save(copy)
        return copy
    }

    private func loadAndRepair(_ stored: [Template], storedID: UUID?, createFile: Bool = false) -> [Template] {
        isReadOnly = false
        let candidates = stored.isEmpty ? [Template.makeDefault(id: storedID ?? UUID())] : stored
        let defaultID = candidates.first(where: { $0.id == storedID })?.id
            ?? candidates.first(where: \.isDefault)?.id
            ?? candidates[0].id
        let repaired = markDefault(in: candidates.map { template in
            var repaired = template
            repaired.timeSignature = template.timeSignature.normalizedForScore
            if TemplateInputValidation.bpm(String(template.tempo.bpm)) == nil {
                repaired.tempo.bpm = min(max(template.tempo.bpm, 40), 240)
            }
            if repaired != template {
                Self.logger.warning("Repaired loaded template in memory \(template.id.uuidString, privacy: .private): meter \(template.timeSignature.numerator)/\(template.timeSignature.denominator) → \(repaired.timeSignature.numerator)/\(repaired.timeSignature.denominator), BPM \(template.tempo.bpm) → \(repaired.tempo.bpm)")
            }
            return repaired
        }, id: defaultID)
        if createFile {
            do {
                try write(repaired)
            } catch {
                Self.logger.error("Could not create the default template file: \(error.localizedDescription, privacy: .private)")
            }
        }
        publish(repaired, defaultID: defaultID)
        return templates
    }

    private func markDefault(in templates: [Template], id: UUID) -> [Template] {
        templates.map { template in
            var template = template
            template.isDefault = template.id == id
            return template
        }
    }

    private func validate(_ template: Template) throws {
        guard template.tracks.count == 1 else { throw StorageError.invalidTrackCount(template.id) }
    }

    private func index(of id: UUID) throws -> Int {
        guard let index = templates.firstIndex(where: { $0.id == id }) else {
            throw StorageError.templateNotFound(id)
        }
        return index
    }

    private func commit(_ templates: [Template], defaultID: UUID) throws {
        guard !isReadOnly else { throw StorageError.unreadableFile }
        try write(templates)
        publish(templates, defaultID: defaultID)
    }

    private func write(_ templates: [Template]) throws {
        let data = try JSONEncoder().encode(templates)
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: storageURL, options: .atomic)
    }

    private func publish(_ templates: [Template], defaultID: UUID) {
        if userDefaults.string(forKey: Self.defaultTemplateKey) != defaultID.uuidString {
            userDefaults.set(defaultID.uuidString, forKey: Self.defaultTemplateKey)
        }
        self.templates = templates
        changes.send()
    }
}
