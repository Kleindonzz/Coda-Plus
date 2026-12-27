import SwiftUI

/// A Coda local playlist: songs from every platform in one list, kept on this
/// device. Supports multi-select batch transfer and batch removal.
struct CodaPlaylistView: View {
    let playlistID: UUID

    @ObservedObject private var store = CodaPlaylistStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var sort: MusicLibrarySort = .original
    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int> = []
    @State private var transferRequest: PlaylistTransferRequest?
    @State private var confirmRemoval = false
    @State private var confirmDelete = false
    @State private var showRename = false
    @State private var renameText = ""
    private let player = PlayerService.shared

    private var playlist: CodaPlaylist? { store.playlist(playlistID) }

    var body: some View {
        Group {
            if let playlist {
                content(playlist)
            } else {
                EmptyStateView(icon: "music.note.list", title: "歌单不存在",
                               subtitle: "它可能已被删除")
                    .frame(maxWidth: .infinity, minHeight: 300)
            }
        }
        .sheet(item: $transferRequest) { request in
            PlaylistTransferSheet(request: request) { _ in
                selectedIDs = []
                isSelecting = false
            }
        }
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $renameText)
            Button("保存") { store.rename(playlistID, name: renameText) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除歌单？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) {
                store.delete(playlistID)
                ToastCenter.shared.show(String(localized: "歌单已删除"))
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("「\(playlist?.name ?? "")」将从本机删除，各平台的歌曲不受影响。")
        }
        .confirmationDialog("从歌单中移除所选的 \(selectedIDs.count) 首？",
                            isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) { removeSelection() }
            Button("取消", role: .cancel) {}
        }
    }

    private func content(_ playlist: CodaPlaylist) -> some View {
        let queue = sort.tracks(playlist.tracks, matching: "")
        let displayed = sort.tracks(playlist.tracks, matching: filter)
        return SongCollectionSplitPage {
            MusicLibraryHeader(title: playlist.name, icon: "music.note.list",
                               tracks: playlist.tracks,
                               subtitle: String(localized: "Coda 歌单 · 本机"),
                               filter: $filter, sort: $sort,
                               selectDownloads: {
                                   selectedIDs = []
                                   isSelecting = true
                               }) {
                player.play(tracks: queue, source: .codaPlaylist(playlistID))
            }
        } content: {
            if isSelecting {
                TrackSelectionBar(
                    selectedCount: selectedIDs.count, totalCount: displayed.count,
                    removeTitle: String(localized: "移除"),
                    onSelectAll: {
                        selectedIDs = selectedIDs.count == displayed.count
                            ? [] : Set(displayed.map(\.id))
                    },
                    onTransfer: {
                        transferRequest = PlaylistTransferRequest(
                            sourceName: playlist.name,
                            tracks: displayed.filter { selectedIDs.contains($0.id) },
                            excludedCodaID: playlistID)
                    },
                    onRemove: { confirmRemoval = true },
                    onDone: {
                        selectedIDs = []
                        isSelecting = false
                    })
            }
            if playlist.tracks.isEmpty {
                EmptyStateView(icon: "music.note.list", title: "歌单暂无歌曲",
                               subtitle: "在歌曲的「收藏…」里加入，或从其他歌单流转过来")
                    .frame(minHeight: 300)
            } else if displayed.isEmpty {
                EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲",
                               subtitle: "试试其他歌名、歌手或专辑")
                    .frame(minHeight: 180)
            } else {
                MusicTrackPanel(
                    tracks: displayed,
                    source: .codaPlaylist(playlistID),
                    playbackQueue: queue,
                    showsLikeButton: true,
                    selection: isSelecting ? $selectedIDs : nil
                )
            }
            PlayerClearanceSpacer()
        }
        .musicLibraryArtworkBackground(playlist.coverURL)
        .musicLibraryNavigationTitle(playlist.name, enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        transferRequest = PlaylistTransferRequest(
                            sourceName: playlist.name, tracks: playlist.tracks,
                            excludedCodaID: playlistID)
                    } label: { Label("流转整个歌单…", systemImage: "arrow.left.arrow.right") }
                        .disabled(playlist.tracks.isEmpty)
                    Button {
                        selectedIDs = []
                        isSelecting = true
                    } label: { Label("选择歌曲…", systemImage: "checkmark.circle") }
                        .disabled(playlist.tracks.isEmpty)
                    Divider()
                    Button {
                        renameText = playlist.name
                        showRename = true
                    } label: { Label("重命名歌单", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("删除歌单", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier("codaPlaylistMoreActions")
            }
        }
        .onChange(of: displayed.map(\.id)) { ids in
            selectedIDs.formIntersection(ids)
        }
    }

    private func removeSelection() {
        let removed = store.remove(trackIDs: selectedIDs, from: playlistID)
        selectedIDs = []
        isSelecting = false
        if removed > 0 {
            ToastCenter.shared.show(String(localized: "已移除 \(removed) 首"))
        }
    }
}
