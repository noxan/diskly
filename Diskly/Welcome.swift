//
//  Welcome.swift
//  Diskly
//
//  Start screen: what to scan.
//

import SwiftUI

struct Welcome: View {
    let model: AppModel
    let cleanUp: () -> Void
    @State private var dropping = false
    // Recomputed on mount/unmount — `DiskVolume.all` is a plain filesystem
    // read, so nothing would redraw the list when a disk is ejected.
    @State private var disks = DiskVolume.all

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
        VStack(spacing: 18) {
            // Scrolls only when the window is too short for the whole list.
            ViewThatFits(in: .vertical) {
                places
                ScrollView { places }
            }
            .background(.quaternary.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack {
                Button("Clean Up…", action: cleanUp)
                Spacer()
                Button("Choose Folder…") { model.open() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    // A button takes one shortcut; this carries the second.
                    .background {
                        Button("Choose Folder…") { model.open() }
                            .keyboardShortcut("o")
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
            }
            .controlSize(.large)
        }
        .frame(width: 420)
        .padding(20)
    }

    private var places: some View {
        // Hide recents that are already one click away as a disk or quick item.
        let pinned = Set((disks.map(\.url) + QuickLocation.all.map(\.url))
            .map { $0.standardizedFileURL.path })
        let recents = model.recents
            .filter { !pinned.contains($0.url.standardizedFileURL.path) }
            .prefix(3)

        return VStack(spacing: 0) {
            ForEach(disks) { disk in
                PlaceRow(icon: disk.url.path == "/" ? "internaldrive" : "externaldrive") {
                    model.openQuick(disk.url)
                } label: {
                    DiskRow(disk: disk)
                }
                Divider().padding(.leading, PlaceRow<DiskRow>.textInset)
            }
            ForEach(QuickLocation.all) { loc in
                PlaceRow(icon: loc.icon) { model.openQuick(loc.url) } label: {
                    Text(loc.name)
                }
            }
            ForEach(recents) { r in
                PlaceRow(icon: "clock") { model.scanRecent(r) } label: {
                    Text(displayName(for: r.url)).lineLimit(1).truncationMode(.middle)
                }
                .help(subtitlePath(for: r.url))
            }
        }
    }
}

/// One clickable line of the start screen: icon, content, hover highlight.
private struct PlaceRow<Label: View>: View {
    static var textInset: CGFloat { 44 }

    let icon: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                label.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(hovering ? Color.primary.opacity(0.07) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct DiskRow: View {
    let disk: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(disk.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\((disk.total - disk.used).byteString) free of \(disk.total.byteString)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(disk.fraction > 0.9 ? Color.red : Color.accentColor)
                            .frame(width: max(3, g.size.width * disk.fraction))
                    }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 2)
    }
}

/// Parent-path help for a recent. Uses the volume's friendly name when
/// the parent is the volume root (otherwise it would just read "/").
private func subtitlePath(for url: URL) -> String {
    let parent = url.deletingLastPathComponent()
    if parent.path == "/" { return displayName(for: parent) }
    return parent.path
}
