import SwiftUI

struct TemplateSettingsView: View {
    @Environment(TemplateManager.self) private var manager
    @State private var editor: Editor?

    private struct Editor: Identifiable {
        let template: Template
        var isNew = false
        var id: UUID { template.id }
    }

    private var orderedTemplates: [Template] {
        manager.templates.filter(\.isDefault) + manager.templates.filter { !$0.isDefault }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("templates.list.title").font(.headline)
                Spacer()
                Button(action: createTemplate) {
                    Label("templates.new", systemImage: "plus")
                }
            }
            .padding(16)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(orderedTemplates, id: \.id) { template in
                        row(template)
                        Divider()
                    }
                }
            }
        }
        .navigationTitle("settings.sidebar.templates")
        .sheet(item: $editor) { item in
            TemplateEditorView(template: item.template, isNew: item.isNew)
        }
    }

    private func row(_ template: Template) -> some View {
        HStack(spacing: 12) {
            Text(template.isDefault ? "⭐" : "")
                .frame(width: 18)
                .accessibilityHidden(!template.isDefault)
                .accessibilityLabel(Text("templates.default"))
            Text(template.name)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if template.tempo.isFreeTempo {
                    Text("templates.free_tempo")
                } else {
                    Text("templates.list.bpm \(template.tempo.bpm)")
                }
            }
            .frame(minWidth: 75, alignment: .trailing)
            Text(template.tempo.isFreeTempo ? "—" : "\(template.timeSignature.numerator)/\(template.timeSignature.denominator)")
                .monospacedDigit()
                .frame(minWidth: 42)
            Button("templates.edit") { editor = Editor(template: template) }
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func createTemplate() {
        let name = TemplateInputValidation.newName(base: String(localized: "templates.new"), in: manager.templates)
        editor = Editor(template: TemplateDraft.newTemplate(from: manager.getDefault(), name: name), isNew: true)
    }
}
