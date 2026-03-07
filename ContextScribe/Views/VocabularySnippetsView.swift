import SwiftUI

struct VocabularySnippetsView: View {
    @EnvironmentObject var appState: AppState
    @State private var vocabularyInput = ""
    @State private var showingAddSnippetSheet = false
    @State private var showingSuggestedSnippets = false
    @State private var suggestedSnippetsList = SnippetManager.suggestedSnippets()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                // SECTION 1: Custom Vocabulary
                VStack(alignment: .leading, spacing: 16) {
                    Text("Custom Vocabulary")
                        .font(.headline)

                    Text("Add words or phrases that the AI should recognize correctly. Paste multiple words separated by commas, semicolons, or newlines.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    // Input area
                    HStack(alignment: .top, spacing: 8) {
                        TextEditor(text: $vocabularyInput)
                            .font(.body)
                            .frame(height: 80)
                            .padding(8)
                            .background(Color(NSColor.textBackgroundColor))
                            .cornerRadius(6)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                            )

                        Button("Add Words") {
                            appState.vocabularyManager.addWords(vocabularyInput)
                            vocabularyInput = ""
                            appState.saveSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vocabularyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    // Word list
                    if !appState.vocabularyManager.words.isEmpty {
                        ScrollView {
                            FlowLayout(spacing: 8) {
                                ForEach(Array(appState.vocabularyManager.words.sorted()), id: \.self) { word in
                                    HStack(spacing: 4) {
                                        Text(word)
                                            .font(.body)
                                        Button {
                                            appState.vocabularyManager.removeWord(word)
                                            appState.saveSettings()
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color(NSColor.controlBackgroundColor))
                                    .cornerRadius(16)
                                }
                            }
                        }
                        .frame(maxHeight: 200)
                        .padding(12)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(8)

                        Text("\(appState.vocabularyManager.words.count) words")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("No custom vocabulary added yet.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(8)
                    }
                }

                Divider()

                // SECTION 2: Snippet Expansion
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Snippet Expansion")
                            .font(.headline)

                        Spacer()

                        Button {
                            showingAddSnippetSheet = true
                        } label: {
                            Label("Add Snippet", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }

                    Text("Create text snippets that expand when you say \"Insert [snippet name]\" or \"Paste [snippet name]\". You can also say \"my\" before the name, e.g. \"Insert my linkedin\".")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    // Suggested snippets section (collapsible)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            showingSuggestedSnippets.toggle()
                        } label: {
                            HStack {
                                Image(systemName: showingSuggestedSnippets ? "chevron.down" : "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 12)
                                Text("Suggested Snippets")
                                    .foregroundColor(.primary)
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)

                        if showingSuggestedSnippets {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Click to add common snippets:")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(.top, 8)

                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                                    ForEach(suggestedSnippetsList) { snippet in
                                        Button {
                                            appState.snippetManager.addSnippet(snippet)
                                            appState.saveSettings()
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "plus.circle")
                                                Text(snippet.key)
                                            }
                                            .font(.caption)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(appState.snippetManager.snippets.contains { $0.key.lowercased() == snippet.key.lowercased() })
                                        .opacity(appState.snippetManager.snippets.contains { $0.key.lowercased() == snippet.key.lowercased() } ? 0.5 : 1.0)
                                    }
                                }
                            }
                            .padding(.bottom, 8)
                        }
                    }
                    .padding(12)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)

                    // Snippet list
                    if !appState.snippetManager.snippets.isEmpty {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(appState.snippetManager.snippets.sorted(by: { $0.createdAt > $1.createdAt })) { snippet in
                                    SnippetRow(
                                        snippet: snippet,
                                        onEdit: { editedSnippet in
                                            appState.snippetManager.updateSnippet(editedSnippet)
                                            appState.saveSettings()
                                        },
                                        onDelete: {
                                            appState.snippetManager.deleteSnippet(id: snippet.id)
                                            appState.saveSettings()
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 8)
                        }
                        .frame(height: 300)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(8)

                        Text("\(appState.snippetManager.snippets.count) snippets")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("No snippets created yet. Add one to get started!")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(8)
                    }
                }
            }
            .padding(20)
        }
        .sheet(isPresented: $showingAddSnippetSheet) {
            AddSnippetSheet { newSnippet in
                appState.snippetManager.addSnippet(newSnippet)
                appState.saveSettings()
            }
        }
    }
}

// MARK: - Flow Layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = FlowResult(
            in: proposal.replacingUnspecifiedDimensions().width,
            subviews: subviews,
            spacing: spacing
        )
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = FlowResult(
            in: bounds.width,
            subviews: subviews,
            spacing: spacing
        )
        for (index, subview) in subviews.enumerated() {
            subview.place(at: result.positions[index], proposal: .unspecified)
        }
    }

    struct FlowResult {
        var size: CGSize = .zero
        var positions: [CGPoint] = []

        init(in maxWidth: CGFloat, subviews: Subviews, spacing: CGFloat) {
            var currentX: CGFloat = 0
            var currentY: CGFloat = 0
            var lineHeight: CGFloat = 0

            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)

                if currentX + size.width > maxWidth && currentX > 0 {
                    // Move to next line
                    currentX = 0
                    currentY += lineHeight + spacing
                    lineHeight = 0
                }

                positions.append(CGPoint(x: currentX, y: currentY))
                currentX += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }

            self.size = CGSize(
                width: maxWidth,
                height: currentY + lineHeight
            )
        }
    }
}

// MARK: - Snippet Row

struct SnippetRow: View {
    let snippet: Snippet
    let onEdit: (Snippet) -> Void
    let onDelete: () -> Void

    @State private var showingEditSheet = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(snippet.key)
                    .font(.headline)
                    .fontWeight(.semibold)

                Text(snippet.content)
                    .font(.body)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button {
                    showingEditSheet = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Edit snippet")

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Delete snippet")
            }
        }
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .sheet(isPresented: $showingEditSheet) {
            EditSnippetSheet(snippet: snippet, onSave: onEdit)
        }
    }
}

// MARK: - Add Snippet Sheet

struct AddSnippetSheet: View {
    @Environment(\.dismiss) var dismiss
    @State private var key = ""
    @State private var content = ""

    let onAdd: (Snippet) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Add Snippet")
                .font(.title2)
                .fontWeight(.bold)

            VStack(alignment: .leading, spacing: 8) {
                Text("Snippet Key")
                    .font(.headline)
                Text("What you'll say to trigger it (e.g., \"cal link\", \"email sig\")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("e.g., cal link", text: $key)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Snippet Content")
                    .font(.headline)
                Text("The text that will be inserted")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextEditor(text: $content)
                    .font(.body)
                    .frame(height: 150)
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                    )
            }

            Spacer()

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Add Snippet") {
                    let snippet = Snippet(key: key, content: content)
                    onAdd(snippet)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(key.isEmpty || content.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 500, height: 500)
    }
}

// MARK: - Edit Snippet Sheet

struct EditSnippetSheet: View {
    @Environment(\.dismiss) var dismiss
    @State private var key: String
    @State private var content: String

    let snippet: Snippet
    let onSave: (Snippet) -> Void

    init(snippet: Snippet, onSave: @escaping (Snippet) -> Void) {
        self.snippet = snippet
        self.onSave = onSave
        _key = State(initialValue: snippet.key)
        _content = State(initialValue: snippet.content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Edit Snippet")
                .font(.title2)
                .fontWeight(.bold)

            VStack(alignment: .leading, spacing: 8) {
                Text("Snippet Key")
                    .font(.headline)
                Text("What you'll say to trigger it (e.g., \"cal link\", \"email sig\")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("e.g., cal link", text: $key)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Snippet Content")
                    .font(.headline)
                Text("The text that will be inserted")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextEditor(text: $content)
                    .font(.body)
                    .frame(height: 150)
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                    )
            }

            Spacer()

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Save Changes") {
                    let updatedSnippet = Snippet(
                        id: snippet.id,
                        key: key,
                        content: content,
                        createdAt: snippet.createdAt
                    )
                    onSave(updatedSnippet)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(key.isEmpty || content.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 500, height: 500)
    }
}
