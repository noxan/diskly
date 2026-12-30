//
//  ContentView.swift
//  Diskly
//

import SwiftUI

struct ContentView: View {
    @State private var model = AppModel()
    @State private var showingCleanup = false
    @State private var dropping = false
    @AppStorage(ViewMode.key) private var mode = ViewMode.sunburst

    private var atHome: Bool { !showingCleanup && model.root == nil }

    var body: some View {
        let _ = model.version       // the subtitle reads the tree
        ZStack {
            // Stacked, not inset: lists would otherwise scroll under the bars.
            VStack(spacing: 0) {
                Group {
                    if showingCleanup {
                        CleanupView(model: model)
                    } else if model.root == nil {
                        Welcome(model: model) { showingCleanup = true }
                    } else {
                        ScanView(model: model, mode: mode)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 0) {
                    if !model.marked.isEmpty {
                        Divider()
                        CleanupBar(model: model)
                    }
                    Divider()
                    PathBar(model: model, showingCleanup: showingCleanup, goHome: goHome)
                }
                .background(.bar)
            }
            .overlay {
                if dropping && atHome {
                    Color.accentColor.opacity(0.08).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard atHome, let url = urls.first else { return false }
                model.scan(dropped: url)
                return true
            } isTargeted: { dropping = $0 }

            // Finder-style Quick Look: floating, non-modal, tracks selection.
            if model.previewing, let node = model.selected {
                PreviewPanel(model: model, node: node)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.previewing)
        // The chart and the list beside it stay whole.
        .frame(minWidth: 800, minHeight: 520)
        .toolbar {
            Toolbar(model: model, mode: $mode, showingCleanup: $showingCleanup, goHome: goHome)
        }
        .navigationTitle(showingCleanup ? "Diskly" : model.current?.name ?? "Diskly")
        .navigationSubtitle(subtitle)
        .focusedSceneValue(model)
        // A scan started from the File menu leaves Clean Up.
        .onChange(of: model.root?.id) { showingCleanup = false }
        // Ejected disks leave Open Recent.
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didUnmountNotification)) { note in
            if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                model.forgetRecents(under: url)
            }
        }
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
        if showingCleanup { return "Clean Up" }
        guard let current = model.current else { return "Choose what to scan" }
        return model.sizeText(current)
    }

    private func goHome() {
        showingCleanup = false
        model.goHome()
    }
}

// MARK: - Toolbar

private struct Toolbar: ToolbarContent {
    let model: AppModel
    @Binding var mode: ViewMode
    @Binding var showingCleanup: Bool
    let goHome: () -> Void

    // Every item is always there, in one order: what can't act is disabled.
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: goHome) { Label("Home", systemImage: "house") }
                .help("Back to the home screen")
                .disabled(!showingCleanup && model.root == nil)
        }
        ToolbarItem(placement: .navigation) {
            Button {
                if showingCleanup { showingCleanup = false }
                else { model.goUp() }
            } label: { Label("Up", systemImage: "chevron.left") }
                .help(showingCleanup ? "Back (⌘[)" : "Up one folder (⌘[)")
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!showingCleanup && model.path.isEmpty)
        }
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $mode) {
                ForEach(ViewMode.allCases) { m in
                    // AppKit reads a segment's name off its image, nothing else.
                    Image(nsImage: NSImage(systemSymbolName: m.icon,
                                           accessibilityDescription: m.title)!)
                        .help(m.help)
                        .tag(m)
                }
            }
            .pickerStyle(.segmented)
            .disabled(showingCleanup)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                .help("Rescan")
                .disabled(showingCleanup || model.root == nil || model.isScanning)
        }
    }
}

// MARK: - Path bar (breadcrumb)

private struct PathBar: View {
    let model: AppModel
    let showingCleanup: Bool
    let goHome: () -> Void

    var body: some View {
        let crumbs = showingCleanup ? [] : model.breadcrumbs
        let atHome = !showingCleanup && model.root == nil
        HStack(spacing: 6) {
            Button(action: goHome) {
                Text("Diskly")
                    .fontWeight(atHome ? .semibold : .regular)
                    .foregroundStyle(atHome ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!atHome)
            .help("Back to the home screen")
            if showingCleanup {
                chevron
                Text("Clean Up").fontWeight(.semibold)
            }
            ForEach(Array(crumbs.enumerated()), id: \.element.id) { i, node in
                chevron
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
            } else if !showingCleanup {
                ScanNotes(model: model)
            }
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 30)
    }

    private var chevron: some View {
        Image(systemName: "chevron.compact.right")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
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

// MARK: - Scan view (mode content)

private struct ScanView: View {
    let model: AppModel
    let mode: ViewMode

    var body: some View {
        let _ = model.version       // the first items replace "Scanning…"
        Group {
            // A disk has its reserved space to show from the first frame.
            if let current = model.current, current.children.isEmpty,
               model.reserved(for: current).isEmpty {
                if model.isScanning {
                    ProgressView("Scanning…")
                } else {
                    ContentUnavailableView("Empty folder", systemImage: "tray")
                }
            } else {
                // Nothing animates while the numbers move under it.
                content.id(model.treeID)
                    .transaction { if model.isScanning { $0.animation = nil } }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .sunburst: SunburstView(model: model)
        case .columns: ColumnsView(model: model)
        case .map: MapView(model: model)
        case .largest: LargestFilesView(model: model)
        }
    }
}

private struct CleanupBar: View {
    @Bindable var model: AppModel

    var body: some View {
        let _ = model.version       // marked folders grow during a scan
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
                .help(model.isScanning
                      ? "Wait for the scan to finish: a half-scanned folder must not be trashed" : "")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }
}


#Preview {
    ContentView()
}
