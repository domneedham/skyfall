import AppIntents
import SwiftUI

/// The one-tap requests: add, change, order, delete.
struct ShortcutsView: View {
    @Bindable var library: Library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.shortcuts) { shortcut in
                        NavigationLink {
                            ShortcutEditor(shortcut: shortcut) { new in
                                if let index = library.shortcuts.firstIndex(where: { $0.id == new.id }) { library.shortcuts[index] = new }
                            }
                        } label: {
                            Label {
                                Text(shortcut.title)
                                Text(shortcut.request).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            } icon: { Image(systemName: shortcut.symbol) }
                        }
                    }
                    .onDelete { library.shortcuts.remove(atOffsets: $0) }
                    .onMove { library.shortcuts.move(fromOffsets: $0, toOffset: $1) }
                    NavigationLink {
                        ShortcutEditor(shortcut: MacShortcut(title: "", symbol: "sparkles", request: "")) { library.shortcuts.append($0) }
                    } label: { Label("New Shortcut", systemImage: "plus") }
                }
                Section {
                    ShortcutsLink().shortcutsLinkStyle(.automaticOutline).frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } header: { Text("Siri and the Action button") } footer: {
                    Text("Say \u{201C}Talk to Skyfall\u{201D}. For the Action button, open Settings \u{203A} Action Button \u{203A} Shortcut and choose Talk to My Mac or one of these.")
                }
            }
            .navigationTitle("Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        // Siri learns the new names.
        .onDisappear { SkyfallShortcuts.updateAppShortcutParameters() }
    }
}

struct ShortcutEditor: View {
    @State var shortcut: MacShortcut
    let save: (MacShortcut) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("Name") { TextField("Last chat", text: $shortcut.title) }
            Section {
                TextField("Open T3 Code and show my last chat", text: $shortcut.request, axis: .vertical).lineLimit(2...6)
            } header: { Text("What your Mac should do") }
            Section("Symbol") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 10) {
                    ForEach(MacShortcut.symbols, id: \.self) { symbol in
                        Button { shortcut.symbol = symbol } label: {
                            Image(systemName: symbol)
                                .frame(width: 44, height: 44)
                                .background(symbol == shortcut.symbol ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(symbol == shortcut.symbol ? .isSelected : [])
                    }
                }
            }
        }
        .navigationTitle("Shortcut")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    shortcut.title = shortcut.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(shortcut)
                    dismiss()
                }
                .disabled(
                    shortcut.title.allSatisfy(\.isWhitespace) || shortcut.request.allSatisfy(\.isWhitespace)
                )
            }
        }
    }
}
