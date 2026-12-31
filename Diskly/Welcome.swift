//
//  Welcome.swift
//  Diskly
//
//  Home screen: what to scan.
//

import SwiftUI

/// Between a headline and what belongs to it, so the two read as one.
private let headlineSpacing: CGFloat = 2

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
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                VStack(spacing: headlineSpacing) {
                    Text("Diskly").font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("See what's filling your disk").font(.title3).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 8) {
                ForEach(disks) { disk in
                    HomeRow(icon: disk.url.path == "/" ? "internaldrive" : "externaldrive",
                            title: disk.name, trailing: disk.freeText,
                            fraction: disk.fraction,
                            help: "Scan \(disk.name)",
                            isDefault: disk.id == disks.first?.id) {
                        model.scan(disk.url)
                    }
                }
                HomeRow(icon: "folder", title: "Other folder",
                        note: "Or drop one anywhere in this window",
                        help: "Choose a folder to scan (⌘O)") {
                    model.open()
                }
            }
            HomeRow(icon: "sparkles", title: "Clean Up",
                    note: "Clear caches of browsers, apps and developer tools",
                    help: "Review what can be cleaned up", action: cleanUp)
        }
        .frame(width: 420)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}

/// One card of the home screen: the whole of it is the button.
private struct HomeRow: View {
    let icon: String
    let title: String
    var trailing = ""
    var note = ""           // the second line, unless there is a usage bar
    var fraction: Double?
    let help: String        // what a click does
    var isDefault = false   // Return presses it
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                ZStack(alignment: .leading) {
                    // Two lines of text set the height, so every card is the same size.
                    VStack(spacing: headlineSpacing) {
                        Text(" ")
                        Text(" ").font(.caption)
                    }
                    .hidden()
                    VStack(alignment: .leading, spacing: headlineSpacing) {
                        HStack {
                            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(trailing).font(.caption).foregroundStyle(.secondary).layoutPriority(1)
                        }
                        if let fraction {
                            CapacityBar(fraction: fraction)
                        } else {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .buttonStyle(CardButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .keyboardShortcut(isDefault ? .defaultAction : nil)
        // The default button no longer looks like one, so the tooltip says it.
        .help(isDefault ? "\(help) (Return)" : help)
        .accessibilityLabel([help, trailing, note].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityInputLabels([title, help])    // Voice Control: "click Clean Up"
    }
}

private struct CardButtonStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        let card = RoundedRectangle(cornerRadius: 10)
        configuration.label
            .background(.quaternary.opacity(0.5), in: card)
            .background(Color.primary.opacity(configuration.isPressed ? 0.1 : hovering ? 0.05 : 0), in: card)
            .contentShape([.interaction, .focusEffect], card)
    }
}

private struct CapacityBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule().fill(fraction > 0.9 ? Color.red : Color.accentColor)
                        .frame(width: max(3, g.size.width * fraction))
                }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

private extension DiskVolume {
    var freeText: String { "\((total - used).byteString) free of \(total.byteString)" }
}
