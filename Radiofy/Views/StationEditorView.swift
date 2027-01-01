import SwiftUI
import PhotosUI

struct StationEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(StationStore.self) private var store

    private let original: Station?
    private let draftID: UUID

    @State private var name: String
    @State private var streams: [StreamSource]
    @State private var newLogoData: Data?
    @State private var previewImage: UIImage?
    @State private var removeLogo = false
    @State private var pickerItem: PhotosPickerItem?

    init(station: Station?) {
        original = station
        draftID = station?.id ?? UUID()
        _name = State(initialValue: station?.name ?? "")
        _streams = State(initialValue: station?.streams ?? [StreamSource()])
    }

    private var displayedLogo: UIImage? {
        if let previewImage { return previewImage }
        if removeLogo { return nil }
        if let original { return store.logo(for: original) }
        return nil
    }

    private var isValid: Bool {
        !name.trimmed.isEmpty && streams.contains { $0.url != nil }
    }

    var body: some View {
        let logoButtonTitle = displayedLogo == nil ? "Choose logo" : "Change logo"

        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        LogoView(image: displayedLogo, name: name,
                                 hue: Station.hue(for: draftID), size: 120)
                        HStack(spacing: 12) {
                            PhotosPicker(selection: $pickerItem, matching: .images) {
                                Label(logoButtonTitle, systemImage: "photo")
                            }
                            .buttonStyle(.glass)

                            if displayedLogo != nil {
                                Button(role: .destructive) { clearLogo() } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section("Name") {
                    TextField("Station name", text: $name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                }

                Section {
                    ForEach(Array(streams.enumerated()), id: \.element.id) { index, stream in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("https://example.com/stream", text: $streams[index].urlString)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                if !stream.urlString.trimmed.isEmpty && stream.url == nil {
                                    Text("Enter a valid http or https address.")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        // The first row is required; all additional rows use native List deletion.
                        .deleteDisabled(index == 0)
                    }
                    .onDelete { removeStreams(at: $0) }
                    .onMove { streams.move(fromOffsets: $0, toOffset: $1) }

                    Button {
                        streams.append(StreamSource())
                    } label: {
                        Label("Add stream", systemImage: "plus.circle.fill")
                    }
                } header: {
                    HStack {
                        Text("Streams")
                        Spacer()
                        EditButton().textCase(nil)
                    }
                } footer: {
                    Text("Streams play in order. If one fails, the next one starts automatically. Playlist links (.pls, .m3u) work too.")
                }
            }
            .navigationTitle(original == nil ? "New station" : "Edit station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!isValid)
                }
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        newLogoData = data
                        previewImage = image
                        removeLogo = false
                    }
                }
            }
        }
    }

    private func removeStreams(at offsets: IndexSet) {
        // Delete from the end so earlier offsets remain valid, and never remove row zero.
        for index in offsets.sorted(by: >) where index > 0 && streams.indices.contains(index) {
            streams.remove(at: index)
        }
    }

    private func clearLogo() {
        newLogoData = nil
        previewImage = nil
        pickerItem = nil
        removeLogo = true
    }

    private func save() {
        var station = original ?? Station(id: draftID, name: "", streams: [])
        station.name = name.trimmed
        station.streams = streams
            .filter { $0.url != nil }
            .map { source in
                var cleaned = source
                cleaned.urlString = source.urlString.trimmed
                return cleaned
            }

        if let data = newLogoData {
            let old = station.logoFileName
            if let file = store.storeLogo(from: data) {
                station.logoFileName = file
                store.removeLogoFile(old)
            }
        } else if removeLogo {
            store.removeLogoFile(station.logoFileName)
            station.logoFileName = nil
        }

        if original == nil { store.add(station) } else { store.update(station) }
        dismiss()
    }
}
