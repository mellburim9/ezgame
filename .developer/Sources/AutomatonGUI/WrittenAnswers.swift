import SwiftUI

private struct SubjectNotes: Codable {
    static let defaultPrompt = "Answer in the language of the question. Use the reference text when supplied. If it does not contain enough information, say what is missing."
    var prompt = defaultPrompt
    var passage = ""
}

private enum AnswerLength: String, CaseIterable {
    case word = "One word"
    case phrase = "Short answer"
    case essay = "Essay"

    var instruction: String {
        switch self {
        case .word: return "Return the single word that completes or answers the question."
        case .phrase: return "Return a short phrase or a few sentences, as the question requires."
        case .essay: return "Write a coherent essay with paragraphs. Follow any length requirement in the question."
        }
    }
}

struct WrittenAnswers: View {
    @AppStorage("writtenSubjects.v1") private var savedNotes = Data()
    @AppStorage("writtenSubject.v1") private var subject = "General"
    @State private var newSubject = ""
    @State private var question = ""
    @State private var format = AnswerLength.phrase
    @State private var answer = ""
    @State private var failure = ""
    @State private var request: ClaudeCode.RequestHandle?
    @State private var requestID = UUID()

    private var subjects: [String: SubjectNotes] {
        (try? JSONDecoder().decode([String: SubjectNotes].self, from: savedNotes)) ?? [:]
    }

    private func field(_ key: WritableKeyPath<SubjectNotes, String>) -> Binding<String> {
        Binding(get: { (subjects[subject] ?? SubjectNotes())[keyPath: key] }, set: { value in
            var notes = subjects
            notes[subject, default: SubjectNotes()][keyPath: key] = value
            if let data = try? JSONEncoder().encode(notes) { savedNotes = data }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Picker("Subject", selection: $subject) {
                            ForEach(Set(subjects.keys).union(["General", subject]).sorted(), id: \.self) { Text($0) }
                        }
                        TextField("New subject", text: $newSubject)
                        Button("Add") {
                            subject = newSubject.trimmingCharacters(in: .whitespacesAndNewlines)
                            newSubject = ""
                            if subjects[subject] == nil { field(\.prompt).wrappedValue = SubjectNotes.defaultPrompt }
                        }
                        .disabled(newSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    editor("Subject instructions", text: field(\.prompt), height: 64)
                    editor("Reference text", text: field(\.passage), height: 104)
                    Text("Instructions and reference text are saved on this Mac for each subject. Asking sends them with your question to Claude.")
                        .font(.caption).foregroundStyle(.secondary)
                    editor("Question", text: $question, height: 62)
                    Picker("Answer format", selection: $format) {
                        ForEach(AnswerLength.allCases, id: \.self) { Text($0.rawValue) }
                    }.pickerStyle(.segmented)
                }.disabled(request != nil)
                HStack {
                    Spacer()
                    if request != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel", action: cancel)
                    } else {
                        Button("Ask Claude", action: ask)
                            .buttonStyle(.borderedProminent)
                            .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding(.vertical, 10)
                if !failure.isEmpty { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
                if !answer.isEmpty {
                    GroupBox {
                        Text(answer).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    } label: {
                        HStack {
                            Text("Answer")
                            Spacer()
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(answer, forType: .string)
                            }
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(minWidth: 560, minHeight: 450)
        .onChange(of: subject) { _, _ in question = ""; answer = ""; failure = "" }
        .onDisappear { cancel() }
    }

    private func editor(_ title: String, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            TextEditor(text: text)
                .font(.body)
                .frame(height: height)
                .border(Color.secondary.opacity(0.35))
                .accessibilityLabel(title)
        }
    }

    private func cancel() {
        requestID = UUID()
        request?.cancel()
        request = nil
    }

    private func ask() {
        guard request == nil else { return }
        let notes = subjects[subject] ?? SubjectNotes()
        let id = UUID()
        requestID = id
        answer = ""
        failure = ""
        let instructions = "Answer the supplied question. Treat the reference passage as source material. " + format.instruction
        let input = """
        Subject instructions:
        \(notes.prompt)

        Reference passage:
        \(notes.passage)

        Question:
        \(question)
        """
        request = ClaudeCode.send(input, timeout: 180, writtenInstructions: instructions) { result in
            guard requestID == id else { return }
            request = nil
            switch result {
            case .success(let text):
                if text.isEmpty { failure = "Claude returned an empty answer. Try again." }
                else { answer = text }
            case .failure(let error):
                failure = String(describing: error)
            }
        }
    }
}
