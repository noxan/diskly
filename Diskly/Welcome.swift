//
//  Welcome.swift
//  Diskly
//
//  Home screen: what to scan.
//

import SwiftUI

struct Welcome: View {
    let model: AppModel
    let cleanUp: () -> Void
    // Recomputed on mount/unmount — `DiskVolume.all` is a plain filesystem
    // read, so nothing would redraw the list when a disk is ejected.
    @State private var disks = DiskVolume.all

    var body: some View {
        // Scrolls only when the window is too short for every disk.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didMountNotification)) { _ in disks = DiskVolume.all }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didUnmountNotification)) { _ in disks = DiskVolume.all }
    }

    private var content: some View {
        VStack(spacing: 24) {
            VStack(spacing: 4) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                Text("Diskly").font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("See what's filling your disk").font(.title3).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                ForEach(disks) { disk in
                    DiskRow(disk: disk, isDefault: disk.id == disks.first?.id) { model.scan(disk.url) }
                }
            }
            VStack(spacing: 12) {
                Button("Choose Other…") { model.open() }
                    .controlSize(.large)
                    .help("Choose a folder to scan (⌘O)")
                Button("Clean Up…", action: cleanUp)
                    .buttonStyle(.link)
                    .help("Free up space by clearing caches")
            }
        }
        .frame(width: 420)
        .padding(20)
    }
}

private struct DiskRow: View {
    let disk: DiskVolume
    let isDefault: Bool     // Return scans it
    let scan: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: disk.url.path == "/" ? "internaldrive" : "externaldrive")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(disk.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\((disk.total - disk.used).byteString) free of \(disk.total.byteString)")
                        .font(.caption).foregroundStyle(.secondary).layoutPriority(1)
                }
                GeometryReader { g in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(disk.fraction > 0.9 ? Color.red : Color.accentColor)
                                .frame(width: max(3, g.size.width * disk.fraction))
                        }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
            Button("Scan", action: scan)
                .keyboardShortcut(isDefault ? .defaultAction : nil)
                .help("Scan \(disk.name)")
                .accessibilityLabel("Scan \(disk.name)")
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
