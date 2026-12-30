//
//  Welcome.swift
//  Diskly
//
//  Home screen: the scan screen before a scan.
//

import SwiftUI

struct Welcome: View {
    private enum Row: Hashable { case disk(URL), home, choose }

    let model: AppModel
    let cleanUp: () -> Void
    // Recomputed on mount/unmount — `DiskVolume.all` is a plain filesystem
    // read, so nothing would redraw the list when a disk is ejected.
    @State private var disks = DiskVolume.all
    @State private var selection: Row?      // by arrow keys
    @State private var pointed: URL?        // the last disk pointed at or selected
    @FocusState private var listFocused: Bool

    private var ringDisk: DiskVolume? {
        disks.first { $0.url == pointed } ?? disks.first { $0.url.path == "/" } ?? disks.first
    }

    var body: some View {
        HStack(spacing: 0) {
            if let disk = ringDisk {
                DiskRing(disk: disk) { model.scan(disk.url) }
            } else {
                Color.clear
            }
            side.frame(width: 320)
        }
        .onChange(of: selection) { _, row in
            if case .disk(let url) = row { pointed = url }
        }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
    }

    private func refresh() {
        disks = DiskVolume.all
        if case .disk(let url) = selection, !disks.contains(where: { $0.url == url }) {
            selection = nil
        }
    }

    private func run(_ row: Row?) {
        switch row {
        case .home: model.scan(QuickLocation.realHome)
        case .choose: model.open()
        case .disk(let url): model.scan(url)
        case nil: if let disk = ringDisk { model.scan(disk.url) }
        }
    }

    private var side: some View {
        VStack(spacing: 0) {
            // Not a section header: that comes with a rule and its own bar.
            Text("Scan").font(.headline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 18).padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            List(selection: $selection) {
                Group {
                    ForEach(disks) { disk in
                        let row = Row.disk(disk.url)
                        PlaceRow(icon: disk.url.path == "/" ? "internaldrive" : "externaldrive",
                                 help: "Scan \(disk.name)", value: disk.freeText,
                                 hover: { pointed = disk.url; selection = nil },
                                 action: { run(row) }) {
                            DiskRow(disk: disk)
                        }
                        .tag(row)
                    }
                    PlaceRow(icon: "house", help: "Scan your home folder",
                             hover: { selection = nil }, action: { run(.home) }) {
                        Text("Home folder")
                    }
                    .tag(Row.home)
                    PlaceRow(icon: "folder", help: "Choose a folder to scan (⌘O)",
                             hover: { selection = nil }, action: { run(.choose) }) {
                        Text("Choose Folder…")
                    }
                    .tag(Row.choose)
                }
                .listRowSeparator(.hidden)
            }
            .scrollContentBackground(.hidden)
            .focused($listFocused)
            .onKeyPress(.return) { run(selection); return .handled }
            .onAppear { listFocused = true }
            Divider()
            PlaceRow(icon: "sparkles", help: "Free up space by clearing caches",
                     hover: { selection = nil }, action: cleanUp) {
                Text("Clean Up…")
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}

/// One clickable line of the home screen: icon, content, hover highlight.
private struct PlaceRow<Label: View>: View {
    let icon: String
    let help: String        // what a click does
    var value = ""
    let hover: () -> Void
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .rowTint(.tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                label.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(hovering ? Color.primary.opacity(0.07) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover {
            hovering = $0
            if $0 { hover() }
        }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(value)
    }
}

private struct DiskRow: View {
    let disk: DiskVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(disk.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            GeometryReader { g in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .frame(width: max(3, g.size.width * disk.fraction))
                            .rowTint(disk.fraction > 0.9 ? Color.red : Color.accentColor)
                    }
            }
            .frame(height: 6)
            Text(disk.freeText).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private extension DiskVolume {
    var freeText: String { "\((total - used).byteString) free of \(total.byteString)" }
}
