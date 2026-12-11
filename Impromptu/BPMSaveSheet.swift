import SwiftUI

/// Recording save and file tempo/time signature edit share the same fields.
struct BPMSaveSheet: View {
    let title: String
    let filename: String?
    let onSave: (Int, TimeSignature) -> Void
    let onCancel: () -> Void

    @EnvironmentObject private var recordingStore: RecordingStore
    @State private var displayedBPM: Int
    @State private var displayedTimeSignature: TimeSignature
    @State private var editingItemID: UUID?
    @State private var showsEditError = false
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
        self._displayedBPM = State(initialValue: initialBPM)
        self._displayedTimeSignature = State(initialValue: initialTimeSignature)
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
        let signature = TimeSignature(numerator: numerator, denominator: denominator)
        guard filename != nil else {
            onSave(bpm, signature)
            return
        }
        guard let editingItemID else {
            showsEditError = true
            return
        }
        switch recordingStore.editBPM(itemID: editingItemID, newBPM: bpm, timeSignature: signature,
                                      displayedBPM: displayedBPM, displayedTimeSignature: displayedTimeSignature) {
        case .success(let item):
            ScoreWindowManager.shared.refresh(item: item)
            onCancel()
        case .failure:
            showsEditError = true
        }
    }

    private func identifyRecording() {
        guard let filename else { return }
        // Studio passes the stem of the recording's first saved file.
        let matches = recordingStore.items.filter {
            $0.savedURLs.first?.deletingPathExtension().lastPathComponent == filename
        }
        if matches.count == 1 { editingItemID = matches.first?.id }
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

            if showsEditError {
                Text("bpm.edit.error")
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
        .onAppear(perform: identifyRecording)
        .onSubmit(submit)
    }
}
