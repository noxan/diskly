//
//  ContentView.swift
//  Diskly
//

import SwiftUI

struct ContentView: View {
    @State private var model = AppModel()
    @State private var showingCleanup = false
    @AppStorage(ViewMode.key) private var mode = ViewMode.sunburst

    var body: some View {
        let _ = model.version       // the subtitle reads the tree
        ZStack {
            Group {
                if showingCleanup {
                    CleanupView(model: model)
                } else if model.root == nil {
                    Welcome(model: model)
                } else {
                    ScanView(model: model, mode: mode)
                }
            }

            // Finder-style Quick Look: floating, non-modal, tracks selection.
            if model.previewing, let node = model.selected {
                PreviewPanel(model: model, node: node)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if model.root == nil && !showingCleanup {
                CleanupPreview { showingCleanup = true }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottomTrailing)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.previewing)
        .toolbar {
            Toolbar(model: model, mode: $mode, showingCleanup: $showingCleanup)
        }
        .navigationTitle(model.current?.name ?? "Disk Usage")
        .navigationSubtitle(showingCleanup ? "" : subtitle)
        .alert("Trash failed", isPresented: Binding(
            get: { model.lastError != nil },
            set: { if !$0 { model.lastError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.lastError ?? "")
        }
        .onChange(of: model.selected) { _, new in
            if new == nil { model.previewing = false }
        }
    }

    private var subtitle: String {
        guard let current = model.current else { return "" }
        return model.scanningNode === current
            ? model.scannedBytes.byteStringFixed : current.size.byteString
    }
}

// MARK: - Welcome (no folder scanned)

private struct Welcome: View {
    @Bindable var model: AppModel
    @State private var dropping = false
    // Recomputed on mount/unmount — `DiskVolume.all` is a plain filesystem
    // read, so nothing would redraw the list when a disk is ejected.
    @State private var disks = DiskVolume.all

    // 4 quick-location buttons + 3 gaps — recents box matches this width.
    private let columnWidth: CGFloat = 4 * 80 + 3 * 10

    var body: some View {
        Group {
            if model.isScanning {
                VStack(spacing: 14) {
                    ProgressView("Scanning… \(model.scannedCount.formatted()) items")
                        .controlSize(.large)
                    Button("Cancel") { model.cancelScan() }
                        .keyboardShortcut(.cancelAction)
                }
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dropping ? Color.accentColor.opacity(0.08) : .clear)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.scan(dropped: url)
            return true
        } isTargeted: { dropping = $0 }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didMountNotification)) { _ in
            disks = DiskVolume.all
        }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didUnmountNotification)) { note in
            disks = DiskVolume.all
            if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                model.forgetRecents(under: url)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Image(systemName: "chart.pie")
                    .font(.system(size: 46))
                    .foregroundStyle(.tint)
                Text("Diskly").font(.largeTitle.weight(.semibold))
                Text("Scan a folder to visualize disk usage, or drag one here.")
                    .foregroundStyle(.secondary)
            }

            Button("Choose Folder…") { model.open() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

            ForEach(disks) { disk in
                Button { model.openQuick(disk.url) } label: {
                    DiskRow(disk: disk)
                }
                .buttonStyle(.plain)
                .frame(width: columnWidth)
            }

            HStack(spacing: 10) {
                ForEach(QuickLocation.all) { loc in
                    Button { model.openQuick(loc.url) } label: {
                        VStack(spacing: 5) {
                            Image(systemName: loc.icon).font(.title2)
                            Text(loc.name).font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 62)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(width: columnWidth)

            // Hide recents that are already one click away as a disk or quick item.
            let pinned = Set((disks.map(\.url) + QuickLocation.all.map(\.url))
                .map { $0.standardizedFileURL.path })
            let recents = model.recents.filter { !pinned.contains($0.url.standardizedFileURL.path) }

            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("RECENT")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    ForEach(recents) { r in
                        Button { model.scanRecent(r) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder").foregroundStyle(.tint)
                                Text(displayName(for: r.url))
                                Spacer(minLength: 12)
                                Text(subtitlePath(for: r.url))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.head)
                            }
                            .padding(.vertical, 5).padding(.horizontal, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .frame(width: columnWidth)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(40)
    }
}

private struct DiskRow: View {
    let disk: DiskVolume

    var body: some View {
        let nearFull = disk.fraction > 0.9
        HStack(spacing: 12) {
            Image(systemName: "internaldrive")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(disk.name).fontWeight(.medium)
                    Spacer()
                    Text("\(disk.used.byteString) of \(disk.total.byteString)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                GeometryReader { g in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(nearFull ? Color.red : Color.accentColor)
                                .frame(width: max(3, g.size.width * disk.fraction))
                        }
                }
                .frame(height: 6)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

// MARK: - Toolbar

private struct Toolbar: ToolbarContent {
    let model: AppModel
    @Binding var mode: ViewMode
    @Binding var showingCleanup: Bool

    var body: some ToolbarContent {
        if showingCleanup || model.root != nil {
            ToolbarItem(placement: .navigation) {
                Button {
                    if showingCleanup { showingCleanup = false }
                    else { model.goUp() }
                } label: { Label("Up", systemImage: "chevron.left") }
                    .help(showingCleanup ? "Back (⌘[)" : "Up one folder (⌘[)")
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!showingCleanup && model.path.isEmpty)
            }
        }
        if !showingCleanup && model.root != nil {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $mode) {
                    ForEach(ViewMode.allCases) { m in
                        Label(m.title, systemImage: m.icon)
                            .labelStyle(.iconOnly)
                            .help(m.title)
                            .tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .help("View: Sunburst, Columns, Map, Largest Files (⌘1–4)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .help("Rescan")
                    .disabled(model.isScanning)
            }
        }
    }
}

// MARK: - Path bar (breadcrumb)

/// Parent-path subtitle for a recent. Uses the volume's friendly name when
/// the parent is the volume root (otherwise the subtitle would just read "/").
private func subtitlePath(for url: URL) -> String {
    let parent = url.deletingLastPathComponent()
    if parent.path == "/" { return displayName(for: parent) }
    return parent.path
}

private struct PathBar: View {
    let model: AppModel

    var body: some View {
        let crumbs = model.breadcrumbs
        HStack(spacing: 6) {
            Button("Diskly") { model.goHome() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Back to the start screen")
            ForEach(Array(crumbs.enumerated()), id: \.element.id) { i, node in
                Image(systemName: "chevron.compact.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                let isLast = i == crumbs.count - 1
                Button {
                    model.navigate(to: i == 0 ? nil : node)
                } label: {
                    Text(node.name.isEmpty ? "/" : node.name)
                        .fontWeight(isLast ? .semibold : .regular)
                        .foregroundStyle(isLast ? Color.primary : Color.secondary)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!isLast)
            }
            Spacer(minLength: 8)
            if model.isScanning {
                ScanStatus(model: model)
            } else {
                ScanNotes(model: model)
            }
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 30)
    }
}

private struct ScanStatus: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("\(model.scannedCount.formatted()) items · \(model.scannedBytes.byteStringFixed)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button { model.cancelScan() } label: {
                Label("Cancel scan", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut(.cancelAction)
            .help("Cancel scan (esc)")
        }
    }
}

/// What the totals leave out. Deliberately not list rows: nothing here can be
/// selected, marked, or trashed.
private struct ScanNotes: View {
    let model: AppModel
    @State private var showing = false

    var body: some View {
        let _ = model.version
        let gap = model.notInScan
        let unreadable = model.unreadable.count
        if gap != nil || unreadable > 0 {
            let parts = [
                gap.map { "\($0.byteString) not in scan" },
                unreadable > 0 ? "\(unreadable) \(unreadable == 1 ? "folder" : "folders") unreadable" : nil,
            ].compactMap { $0 }
            Button { showing.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                    Text(parts.joined(separator: " · "))
                    Image(systemName: "chevron.up").font(.caption2).accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showing, arrowEdge: .top) { details(gap, unreadable) }
        }
    }

    private func details(_ gap: Int64?, _ unreadable: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let gap {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Not in scan")
                        Spacer()
                        Text(gap.byteString).monospacedDigit()
                    }
                    Text("Used on this disk, but not found by the last full scan.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if unreadable > 0 {
                Label("^[\(unreadable) folder](inflect: true) couldn't be read",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                // EPERM is macOS privacy protection; EACCES is plain file
                // permissions, which Full Disk Access doesn't change.
                if model.unreadable.values.contains(EPERM) {
                    Button("Open Full Disk Access Settings…") {
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
    }
}

/// Shared right-click menu for a file node, used by every scan view.
@ViewBuilder
func nodeContextMenu(_ model: AppModel, _ node: FileNode) -> some View {
    if node.isAggregate {
        Button("Open") { model.drill(into: node) }
    } else {
        if node.canOpen {
            Button("Drill In") { model.drill(into: node) }
        }
        Button("Preview") { model.startPreview(node) }
            .keyboardShortcut(" ", modifiers: [])
        Button("Reveal in Finder") { model.reveal(node) }
        if node.isDirectory {
            Button("Rescan Folder") { model.rescan(node) }
                .disabled(model.isScanning)
        }
        Divider()
        Button(model.isMarked(node) ? "Unmark" : "Mark for Deletion") {
            model.toggleMark(node)
        }
        .disabled(node.parent == nil)
    }
}

// MARK: - Scan view (mode content + bottom bars)

private struct ScanView: View {
    let model: AppModel
    let mode: ViewMode

    var body: some View {
        Group {
            if let current = model.current, current.children.isEmpty {
                if model.isScanning {
                    ProgressView("Scanning…")
                } else {
                    ContentUnavailableView("Empty folder", systemImage: "tray")
                }
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if !model.marked.isEmpty {
                    Divider()
                    CleanupBar(model: model)
                }
                Divider()
                PathBar(model: model)
            }
            .background(.bar)
        }
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .sunburst: SunburstView(model: model)
        case .columns: ColumnsView(model: model)
        default: treemap
        }
    }

    @ViewBuilder private var treemap: some View {
        @Bindable var model = model
        if let current = model.current {
            TreemapView(node: current,
                        version: model.version,
                        markedIDs: Set(model.marked.keys),
                        selected: $model.selected,
                        hovered: $model.hovered,
                        onDrill: { model.drill(into: $0) },
                        onToggleMark: { model.toggleMark($0) },
                        onPreview: { model.togglePreview() },
                        menu: { nodeContextMenu(model, $0) })
                .padding(6)
        }
    }
}

private struct CleanupBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash.circle.fill")
                .foregroundStyle(.red)
                .imageScale(.large)
            Text("^[\(model.marked.count) item](inflect: true) marked")
                .font(.callout.weight(.medium))
            Text(model.markedTotal.byteString)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button("Clear") { model.clearMarks() }
            Button("Move to Trash") { model.cleanMarked() }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!model.canTrash)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }
}


#Preview {
    ContentView()
}
