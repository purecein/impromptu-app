import AppKit
import SwiftUI

struct SoundFontSettingsRow {
    let name: String
    let detail: String
    let defaultBadge: String?
    let file: URL?

    init(font: StudioSoundFont) {
        name = font.id == StudioSoundFont.dlsID ? font.displayName : font.id
        file = font.path
        if font.source == .builtin {
            detail = String(localized: "settings.soundfont.gm")
            defaultBadge = String(localized: "settings.soundfont.default")
        } else {
            let size = font.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                ?? String(localized: "settings.soundfont.size_unavailable")
            detail = String(localized: "settings.soundfont.presets \(font.presets.count) \(size)")
            defaultBadge = nil
        }
    }

    static func unreadableWarning(count: Int) -> String? {
        guard count > 0 else { return nil }
        return String(localized: "settings.soundfont.unreadable \(count)")
    }
}

struct SoundFontSettingsView: View {
    @Environment(SoundFontManager.self) private var manager

    var body: some View {
        Form {
            Section {
                folderControls
            }
            Section {
                let fonts = manager.isScanning ? manager.fonts.prefix(1) : manager.fonts[...]
                ForEach(fonts, id: \.path) { font in
                    fontRow(SoundFontSettingsRow(font: font))
                }
            } footer: {
                if !manager.isScanning,
                   let warning = SoundFontSettingsRow.unreadableWarning(count: manager.unreadableFileCount) {
                    Text(warning)
                        .foregroundStyle(.orange)
                }
            }
            Section("settings.soundfont.sites") {
                ForEach(SoundFontSites.all, id: \.url) { site in
                    siteRow(site)
                }
            }
            Text("settings.soundfont.instructions")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .navigationTitle("settings.sidebar.soundfont")
    }

    private var folderControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("settings.soundfont.folder")
                    .fontWeight(.semibold)
                    .fixedSize()
                let path = (manager.folder.path as NSString).abbreviatingWithTildeInPath
                Text(verbatim: path)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
                    .textSelection(.enabled)
            }
            HStack {
                Button("settings.soundfont.change", action: chooseFolder)
                Button("settings.soundfont.open_folder") { NSWorkspace.shared.open(manager.folder) }
                    .disabled(manager.isFolderMissing)
                Button("settings.soundfont.rescan") { manager.rescan() }
                    .disabled(manager.isScanning)
                if manager.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text("settings.soundfont.scanning"))
                }
            }
            .controlSize(.small)

            if manager.isFolderMissing {
                Text("settings.soundfont.folder_missing")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func fontRow(_ row: SoundFontSettingsRow) -> some View {
        let label = HStack {
            Text(verbatim: row.name)
                .fontWeight(.medium)
            Text(row.detail)
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 0)
        }
        if let file = row.file {
            HStack {
                label
                Menu {
                    revealInFinder(file)
                } label: {
                    Image(systemName: "ellipsis")
                        .accessibilityLabel(Text("settings.soundfont.row_actions"))
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .contentShape(Rectangle())
            .contextMenu { revealInFinder(file) }
        } else {
            HStack {
                label
                if let badge = row.defaultBadge {
                    Text(badge)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func revealInFinder(_ file: URL) -> some View {
        Button("settings.soundfont.reveal_file") {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    private func siteRow(_ site: SoundFontSite) -> some View {
        Button {
            NSWorkspace.shared.open(site.url)
        } label: {
            HStack {
                Text(site.name)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.accentColor)
                Text(site.description)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(verbatim: "↗")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = manager.folder
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: "settings.soundfont.change_title")
        alert.informativeText = String(localized: "settings.soundfont.change_message")
        alert.addButton(withTitle: String(localized: "settings.soundfont.change"))
        alert.addButton(withTitle: String(localized: "settings.soundfont.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        manager.changeFolder(to: folder)
    }
}
