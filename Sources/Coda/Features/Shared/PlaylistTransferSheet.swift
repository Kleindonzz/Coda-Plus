import SwiftUI

/// Songs waiting to be moved, with where they came from for the sheet title.
struct PlaylistTransferRequest: Identifiable {
    let id = UUID()
    /// The source list's name; a new destination playlist starts with it.
    let sourceName: String
    let tracks: [Track]
    /// The Coda / platform playlist the songs come from, left out of the
    /// destinations so a list cannot be transferred into itself.
    var excludedCodaID: UUID?
    var excludedPlaylistID: Int?
}

/// 流转：把歌曲导入到另一个歌单 — Coda 本地歌单、各平台自建歌单或「我喜欢」，
/// 也可以新建一个歌单接收（整单导入/导出）。跨平台歌曲按严格匹配找对应版本，
/// 找不到的会报告数量，不会误加。
struct PlaylistTransferSheet: View {
    let request: PlaylistTransferRequest
    var onDone: ((PlaylistTransfer.Result) -> Void)?

    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @ObservedObject private var coda = CodaPlaylistStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isTransferring = false
    /// The destination a new playlist is being named for: "coda" or a provider id.
    @State private var creatingFor: String?
    @State private var newName = ""

    private var platforms: [MusicProvider] {
        mode.providers.filter { $0.supportsFavoriteChanges || $0.supports(.playlistTrackAddition) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("将 \(request.tracks.count) 首歌曲流转到…")
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
                codaSection
                ForEach(platforms) { provider in
                    platformSection(provider)
                }
                if platforms.isEmpty {
                    Section {
                        Text("登录音乐平台后，还可以流转到各平台的歌单与「我喜欢」。")
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .nativeTabBarScrolling()
            #if os(iOS)
            .scrollDismissesKeyboard(.immediately)
            #endif
            .navigationTitle("流转歌曲")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isTransferring)
                }
            }
            .overlay { if isTransferring { ProgressView() } }
            .disabled(isTransferring)
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 440, height: 560)
        #endif
    }

    // MARK: - Destinations

    private var codaSection: some View {
        Section("Coda 歌单") {
            ForEach(coda.playlists.filter { $0.id != request.excludedCodaID }) { playlist in
                destinationRow(name: playlist.name,
                               detail: String(localized: "\(playlist.tracks.count) 首 · 本机"),
                               coverURL: playlist.coverURL, playlistID: nil) {
                    run(.coda(playlist.id))
                }
            }
            if creatingFor == "coda" {
                creationRow { run(.newCoda(name: newName)) }
            } else {
                newPlaylistRow { beginCreating(for: "coda") }
            }
        }
    }

    private func platformSection(_ provider: MusicProvider) -> some View {
        Section {
            platformRows(provider)
        } header: {
            Text(provider.name)
        }
    }

    @ViewBuilder
    private func platformRows(_ provider: MusicProvider) -> some View {
        if provider.supportsFavoriteChanges {
            let liked = mode.likedPlaylist(of: provider)
            destinationRow(name: liked?.name ?? String(localized: "我喜欢的音乐"),
                           detail: liked.map { String(localized: "\($0.trackCount) 首") }
                               ?? String(localized: "红心歌曲"),
                           coverURL: liked?.coverURL, playlistID: liked?.id, icon: "heart.fill") {
                run(.liked(provider))
            }
        }
        if provider.supports(.playlistTrackAddition) {
            ForEach(account.createdPlaylists(on: provider)
                .filter { $0.id != request.excludedPlaylistID }) { playlist in
                destinationRow(name: playlist.name,
                               detail: String(localized: "\(playlist.trackCount) 首"),
                               coverURL: playlist.coverURL, playlistID: playlist.id) {
                    run(.platform(provider, playlistID: playlist.id, name: playlist.name))
                }
            }
            if provider.supports(.playlistCreation) {
                if creatingFor == provider.rawValue {
                    creationRow { run(.newPlatform(provider, name: newName)) }
                } else {
                    newPlaylistRow { beginCreating(for: provider.rawValue) }
                }
            }
        }
    }

    private func destinationRow(name: String, detail: String, coverURL: String?,
                                playlistID: Int?, icon: String? = nil,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.control) {
                Group {
                    if let coverURL, !coverURL.isEmpty {
                        PlaylistArtwork(coverURL: URL(string: coverURL), playlistID: playlistID,
                                        pixelSize: 120, animated: false)
                    } else if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 20))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.accent)
                    } else {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.quaternary)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(Theme.Typography.body.weight(.semibold)).lineLimit(1)
                    Text(detail).font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(name))
    }

    private func newPlaylistRow(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("新建歌单并导入", systemImage: "plus.circle")
                .font(Theme.Typography.body.weight(.medium))
        }
        .buttonStyle(.plain)
    }

    private func creationRow(confirm: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            TextField("歌单名称", text: $newName)
                .textFieldStyle(.plain)
                #if os(iOS)
                .submitLabel(.done)
                #endif
                .onSubmit { if !newName.trimmingCharacters(in: .whitespaces).isEmpty { confirm() } }
            Button("创建并导入") { confirm() }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消") { creatingFor = nil }
        }
        .buttonStyle(.borderless)
    }

    private func beginCreating(for key: String) {
        newName = request.sourceName
        creatingFor = key
    }

    private func run(_ destination: PlaylistTransfer.Destination) {
        guard !isTransferring, !request.tracks.isEmpty else { return }
        isTransferring = true
        Task {
            defer { isTransferring = false }
            do {
                let result = try await PlaylistTransfer.transfer(request.tracks, to: destination)
                ToastCenter.shared.show(result.summary)
                onDone?(result)
                dismiss()
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(String(localized: "流转失败：\(error.localizedDescription)"))
            }
        }
    }
}

/// The bar above a song list in multi-select mode: count, select all,
/// batch transfer, batch remove (own playlists) and done.
struct TrackSelectionBar: View {
    let selectedCount: Int
    let totalCount: Int
    var isBusy = false
    /// Nil hides the remove button (lists the user does not own).
    var removeTitle: String?
    let onSelectAll: () -> Void
    let onTransfer: () -> Void
    var onRemove: (() -> Void)?
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.control) {
            Text("已选择 \(selectedCount) 首")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(selectedCount == totalCount && totalCount > 0
                   ? String(localized: "取消全选") : String(localized: "全选")) {
                onSelectAll()
            }
            .keyboardShortcut("a", modifiers: .command)
            .accessibilityIdentifier("select-all-tracks")
            Button("流转") { onTransfer() }
                .disabled(selectedCount == 0)
                .accessibilityIdentifier("transfer-selected-tracks")
            if let removeTitle, let onRemove {
                Button(removeTitle, role: .destructive) { onRemove() }
                    .disabled(selectedCount == 0)
                    .accessibilityIdentifier("remove-selected-tracks")
            }
            Button("完成") { onDone() }
                .accessibilityIdentifier("finish-select-tracks")
        }
        .font(Theme.Typography.body.weight(.medium))
        .buttonStyle(.borderless)
        .disabled(isBusy)
        .padding(.horizontal, Theme.Layout.contentInset)
        .padding(.vertical, Theme.Spacing.small)
        .aboveHorizontalScroller()
    }
}
