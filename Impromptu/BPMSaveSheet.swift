import SwiftUI

/// Recording save and file tempo/time signature edit share the same fields.
struct BPMSaveSheet: View {
    let title: String
    let filename: String?
    let onSave: (Int, TimeSignature) -> Void
    let onCancel: () -> Void

    @State private var bpmText: String
    @State private var numeratorText: String
    @State private var denominatorText: String

    init(
        title: String,
        filename: String? = nil,
        initialBPM: Int,
        initialTimeSignature: TimeSignature,
        onSave: @escaping (Int, TimeSignature) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.filename = filename
        self.onSave = onSave
        self.onCancel = onCancel
        self._bpmText = State(initialValue: String(initialBPM))
        self._numeratorText = State(initialValue: String(initialTimeSignature.numerator))
        self._denominatorText = State(initialValue: String(initialTimeSignature.denominator))
    }

    private var bpmValue: Int? {
        guard let n = Int(bpmText), (20...300).contains(n) else { return nil }
        return n
    }

    private var numerator: Int? { TemplateInputValidation.numerator(numeratorText) }
    private var denominator: Int? { TemplateInputValidation.denominator(denominatorText) }

    private func submit() {
        guard let bpm = bpmValue, let numerator, let denominator else { return }
        onSave(bpm, TimeSignature(numerator: numerator, denominator: denominator))
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)

                if let filename {
                    Text(verbatim: filename)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("bpm.hint.edit")
                        .foregroundStyle(.secondary)
                } else {
                    Text("bpm.hint")
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("templates.bpm")
                    TextField("templates.bpm", text: $bpmText)
                        .labelsHidden()
                        .frame(width: 70)
                }
                GridRow {
                    Text("templates.time_signature")
                    HStack(spacing: 8) {
                        TextField("templates.time_signature.numerator", text: $numeratorText)
                            .labelsHidden()
                            .frame(width: 40)
                        Text("/")
                            .accessibilityHidden(true)
                        TextField("templates.time_signature.denominator", text: $denominatorText)
                            .labelsHidden()
                            .frame(width: 40)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)

            if numerator == nil || denominator == nil {
                VStack(alignment: .leading, spacing: 3) {
                    if numerator == nil { Text("templates.validation.numerator") }
                    if denominator == nil { Text("templates.validation.denominator") }
                }
                .font(.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button(role: .cancel, action: onCancel) {
                    Text("bpm.button.cancel").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.escape, modifiers: [])

                Button(action: submit) {
                    Text("bpm.button.save").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(bpmValue == nil || numerator == nil || denominator == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
        .onSubmit(submit)
    }
}
