import SwiftUI
import DisplayPilotCore

struct ProfilesView: View {
    @EnvironmentObject var hub: DisplayHub
    @State private var newName = ""
    @State private var newSymbol = "briefcase"
    @State private var renaming: UUID?
    @State private var renameText = ""

    private let symbols = ["briefcase", "film", "gamecontroller", "moon.stars", "sun.max", "paintbrush", "book", "rectangle.3.group"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Profiles").font(.title3.bold())
                Text("Snapshot brightness, contrast, volume, color and resolution of every display, then restore it in one click from the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Picker("", selection: $newSymbol) {
                    ForEach(symbols, id: \.self) { Image(systemName: $0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 60)
                TextField("Profile name (e.g. Work, Movie night)", text: $newName)
                    .onSubmit(save)
                Button("Save Current Setup", action: save)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if hub.profiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack").font(.system(size: 40)).foregroundStyle(.tertiary)
                    Text("No profiles yet.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(hub.profiles) { profile in
                        HStack(spacing: 10) {
                            Image(systemName: profile.symbol).frame(width: 22)
                            if renaming == profile.id {
                                TextField("", text: $renameText)
                                    .onSubmit {
                                        hub.renameProfile(profile.id, to: renameText)
                                        renaming = nil
                                    }
                            } else {
                                VStack(alignment: .leading) {
                                    Text(profile.name).font(.headline)
                                    Text("\(profile.entries.count) display\(profile.entries.count == 1 ? "" : "s")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Apply") { hub.apply(profile) }
                            Menu {
                                Button("Update with Current Setup") { hub.updateProfile(profile) }
                                Button("Rename") {
                                    renameText = profile.name
                                    renaming = profile.id
                                }
                                Divider()
                                Button("Delete", role: .destructive) { hub.deleteProfile(profile.id) }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(20)
    }

    private func save() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        hub.saveProfile(named: name, symbol: newSymbol)
        newName = ""
    }
}
