import SwiftUI

struct MutedWordsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var draft = ""
    @FocusState private var editing: Bool

    private func add() {
        guard model.mutedWords.add(draft) else { return }
        draft = ""
        editing = false
    }

    var body: some View {
        let words = model.mutedWords.words
        let issue = model.mutedWords.problem(with: draft)
        List {
            Section {
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    TextField("Word or phrase", text: $draft).focused($editing)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .submitLabel(.done).onSubmit(add)
                    Button("Add", action: add)
                        .buttonStyle(.prominent).buttonBorderShape(.capsule).controlSize(.large)
                        .disabled(issue != nil)
                }
                if let issue, issue != .empty {
                    Label(issue.rawValue, systemImage: "info.circle").font(.subheadline).foregroundStyle(Color.meshDetail)
                }
            } footer: {
                Text("Applies to new texts on this device. Matches any part of a word, ignoring case and accents.")
            }

            if !words.isEmpty {
                Section("Muted on this device · \(words.count) of \(MutedWords.limit)") {
                    ForEach(words, id: \.self) { word in
                        HStack {
                            Text(word).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(role: .destructive) {
                                model.mutedWords.remove(word)
                            } label: {
                                Image(systemName: "minus.circle").font(.title3)
                                    .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                            }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(word)")
                        }
                    }
                    .onDelete { indices in
                        for index in indices { model.mutedWords.remove(words[index]) }
                    }
                }
            }

            Section("How it works") {
                Label("Mesh discards matching texts in private chats and Everyone nearby. No alerts or Watch previews.", systemImage: "eye.slash")
                Label("Touch and hold “Message hidden” to report or block the sender.", systemImage: "hand.raised")
                Label("Muting also hides incoming live typing and texts over 4 MiB.", systemImage: "ellipsis.message")
                Label("Your list never filters calls for help or safety updates.", systemImage: "sos")
            }
            .font(.subheadline)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Muted words")
        .navigationBarTitleDisplayMode(.inline)
    }
}
