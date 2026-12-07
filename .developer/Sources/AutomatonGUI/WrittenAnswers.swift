import SwiftUI

struct WrittenAnswers: View {
    @AppStorage("writtenScanPrompt") private var prompt = WrittenPrompt.initial

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prompt sent with the screen scan").font(.headline)
            TextEditor(text: $prompt)
                .font(.body)
                .accessibilityLabel("Written answer prompt")
                .border(Color.secondary.opacity(0.35))
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 180)
    }
}
