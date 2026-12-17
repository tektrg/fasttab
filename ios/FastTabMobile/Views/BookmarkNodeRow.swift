import SwiftUI
import FastTabSync

/// One row in the flattened bookmark tree — either a folder header or a
/// bookmark leaf. Folders and bookmarks share the same row shape and the same
/// swipe actions, so their Delete/Move buttons render identically. Each row
/// carries its own swipe actions exactly once: the tree is flattened in
/// `BookmarkTreeView` (no nested `DisclosureGroup`s) precisely because swipe
/// actions attached to a `DisclosureGroup` container leak onto its expanded
/// child rows, which made SwiftUI accumulate duplicate Delete/Move buttons on
/// nested bookmarks.
struct BookmarkNodeRow: View {
    let node: BookmarkTreeNode
    let depth: Int
    let isExpanded: Bool
    let onToggleExpand: (BookmarkTreeNode) -> Void
    let onSelectBookmark: (URL) -> Void
    let onOpenInReader: (URL, String) -> Void
    let onToast: (String) -> Void
    let onDelete: (BookmarkTreeNode) -> Void
    let onMove: (BookmarkTreeNode) -> Void
    let onDeleteFolder: (BookmarkTreeNode) -> Void
    let onMoveFolder: (BookmarkTreeNode) -> Void
    let onNewSubfolder: (BookmarkTreeNode) -> Void
    /// Drag payload for a bookmark that can be dropped onto a folder (nil = not
    /// draggable). Attached inside the context menu, so iOS lifts the drag as
    /// soon as the finger moves while the menu preview is up.
    var dragItem: (() -> NSItemProvider)? = nil

    /// Every bookmark leaf in this node's subtree — the rows a folder
    /// delete/move actually sends a command for, since the tree has no
    /// folder-level command (each leaf is one per-bookmark command).
    private var leafBookmarks: [BookmarkTreeNode] {
        BookmarkTreeBuilder.collectLeaves(from: node)
    }

    /// A folder is swipe-operable only when (a) it's a *real* folder, not the
    /// synthetic "Other Bookmarks" aggregate (which merges every source's
    /// unfiled bookmarks and has no folderPath of its own), and (b) every
    /// bookmark inside it is writable — Safari stays read-only everywhere, so
    /// a folder holding any Safari bookmark can't be fully deleted or moved.
    private var canOperateFolder: Bool {
        guard node.isFolder else { return false }
        let leaves = leafBookmarks
        guard !leaves.isEmpty else { return false }
        let path = BookmarkTreeBuilder.folderPathComponents(of: node)
        guard !path.isEmpty else { return false }
        guard leaves.contains(where: {
            BookmarkTreeBuilder.splitPath($0.bookmarkItem?.folderPath ?? "").starts(with: path)
        }) else { return false }
        return leaves.allSatisfy { !($0.source?.browserName.lowercased().contains("safari") ?? false) }
    }

    /// Move additionally needs every leaf on the *same* Mac: the destination
    /// picker scopes to one device, so a folder spanning several Macs can't
    /// move anywhere as a unit. Delete has no such restriction — each leaf
    /// goes to its own Mac.
    private var canMoveFolder: Bool {
        guard canOperateFolder else { return false }
        let leaves = leafBookmarks
        guard let firstDevice = leaves.first?.source?.deviceID else { return false }
        return leaves.allSatisfy { $0.source?.deviceID == firstDevice }
    }

    /// A bookmark leaf is only writable outside Safari (its backend silently
    /// refuses writes, so offering the swipe would look like it worked).
    private var isBookmarkWritable: Bool {
        !(node.source?.browserName.lowercased().contains("safari") ?? false)
    }

    private var canCreateSubfolder: Bool {
        guard node.isFolder else { return false }
        guard !node.id.contains("$synthetic") else { return false }
        let path = BookmarkTreeBuilder.folderPathComponents(of: node)
        guard !path.isEmpty else { return false }
        let leaves = leafBookmarks
        if leaves.isEmpty { return true }
        return leaves.contains { !($0.source?.browserName.lowercased().contains("safari") ?? false) }
    }

    private var canDelete: Bool {
        node.isFolder ? (canOperateFolder && FolderDeletePlanner.blockReason(for: node) == nil) : isBookmarkWritable
    }

    /// Safari folders show Delete Folder disabled in the menu, with the reason,
    /// rather than hiding it (owner decision 2026-11-10).
    private var folderDeleteDisabledReason: String? {
        guard node.isFolder, !canDelete,
              FolderDeletePlanner.blockReason(for: node) == FolderDeletePlanner.safariReason else { return nil }
        return FolderDeletePlanner.safariReason
    }

    private var canMove: Bool {
        node.isFolder ? canMoveFolder : isBookmarkWritable
    }

    var body: some View {
        HStack(spacing: DS.Space.sm) {
            rowContent
            if let dragItem {
                // Drag handle: a long press here lifts the row straight away.
                // Kept outside the context menu, which would swallow the drag.
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.medium))
                    .foregroundStyle(DS.Style.tertiary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                    .onDrag(dragItem)
                    .accessibilityLabel("Drag to folder")
                    .accessibilityIdentifier("bookmark-drag-\(node.title)")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // One shared Delete shape for folders and bookmarks, so the two
            // look identical. The folder variant still asks for confirmation
            // first (it removes a whole subtree); a bookmark deletes directly.
            if canDelete {
                Button(role: .destructive) {
                    if node.isFolder {
                        onDeleteFolder(node)
                    } else {
                        onDelete(node)
                    }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if canCreateSubfolder {
                Button {
                    onNewSubfolder(node)
                } label: {
                    Label("Subfolder", systemImage: "folder.badge.plus")
                }
                .tint(DS.Tint.swipeFolder)
            }
            if canMove {
                Button {
                    if node.isFolder {
                        onMoveFolder(node)
                    } else {
                        onMove(node)
                    }
                } label: {
                    Label("Move", systemImage: "folder")
                }
                .tint(DS.Tint.action)
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: DS.Space.sm) {
            // Tree indentation: each level pushes the row content right by a
            // fixed step, in place of a DisclosureGroup's native indent.
            Color.clear
                .frame(width: CGFloat(depth) * 20)
                .frame(maxHeight: 1)

            if node.isFolder {
                Image(systemName: "folder.fill")
                    .foregroundStyle(DS.Tint.bookmark)
                    .font(.system(size: DS.IconSize.row))
                Text(node.title)
                    .font(DS.Font.body.weight(.medium))
                    .foregroundStyle(DS.Style.primary)
                Spacer()
                DSCountPill(node.totalCount)
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.Style.secondary)
            } else {
                Image(systemName: "bookmark")
                    .foregroundStyle(DS.Style.secondary)
                    .font(.system(size: DS.IconSize.compactRow))
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(node.title)
                        .font(DS.Font.body)
                        .lineLimit(1)
                    if let url = node.url {
                        Text(url)
                            .font(DS.Font.meta)
                            .foregroundStyle(DS.Style.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if node.isFolder {
                onToggleExpand(node)
            } else if let urlStr = node.url, let url = URL(string: urlStr) {
                onSelectBookmark(url)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(node.isFolder ? "bookmark-folder-\(node.title)" : "bookmark-row-\(node.title)")
        .accessibilityValue(node.isFolder ? "\(node.totalCount)" : "")
        .contextMenu {
            if node.isFolder {
                if canCreateSubfolder {
                    Button {
                        onNewSubfolder(node)
                    } label: {
                        Label("New Subfolder…", systemImage: "folder.badge.plus")
                    }
                }

                if canMoveFolder {
                    Button {
                        onMoveFolder(node)
                    } label: {
                        Label("Move Folder", systemImage: "folder")
                    }
                }

                if canDelete {
                    Divider()
                    Button(role: .destructive) {
                        onDeleteFolder(node)
                    } label: {
                        Label("Delete Folder", systemImage: "trash")
                    }
                }
                if let reason = folderDeleteDisabledReason {
                    Divider()
                    Button(role: .destructive) {} label: {
                        Label("Delete Folder", systemImage: "trash")
                        Text(reason)
                    }
                    .disabled(true)
                }
            } else if let urlStr = node.url, let url = URL(string: urlStr) {
                Button {
                    onOpenInReader(url, node.title)
                } label: {
                    Label("Open in Reader", systemImage: "doc.plaintext")
                }

                Link(destination: url) {
                    Label("Open in Safari", systemImage: "safari")
                }

                ShareLink(item: url) {
                    Label("Share Link", systemImage: "square.and.arrow.up")
                }

                Button {
                    UIPasteboard.general.string = urlStr
                    onToast("URL Copied")
                } label: {
                    Label("Copy URL", systemImage: "doc.on.doc")
                }

                Button {
                    SyncConsumer.shared.sendOpenOnMac(url: urlStr, title: node.title)
                    onToast("Sent to Mac")
                } label: {
                    Label("Open on Mac", systemImage: "laptopcomputer")
                }

                Button {
                    let saved = SavedOnIPhoneStore.shared.readLater(url: urlStr, title: node.title)
                    onToast(saved ? "Added to FastTab List" : "Can't add this link")
                } label: {
                    Label("Read Later", systemImage: "eyeglasses")
                }

                if isBookmarkWritable {
                    Divider()

                    Button {
                        onMove(node)
                    } label: {
                        Label("Move to Folder", systemImage: "folder")
                    }

                    Button(role: .destructive) {
                        onDelete(node)
                    } label: {
                        Label("Delete Bookmark", systemImage: "trash")
                    }
                }
            }
        }
    }
}
