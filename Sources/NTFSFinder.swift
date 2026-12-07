import SwiftUI

@main
struct NTFSFinder: App {
    @NSApplicationDelegateAdaptor(FormatWindow.self) private var formatter
    @StateObject private var volumes = Volumes()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        Window("NTFS Finder", id: "volumes") {
            VolumesView(volumes: volumes, showFormat: { formatter.present() })
                .frame(minWidth: 550, minHeight: 370)
                .task { volumes.start() }
                .task(id: phase) {
                    if phase == .active { await volumes.refreshDriver() }
                }
        }
        .defaultSize(width: 650, height: 430)
    }
}

private struct VolumesView: View {
    @ObservedObject var volumes: Volumes
    let showFormat: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 46, height: 46)
                    .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("External NTFS volumes")).font(.title2.weight(.semibold))
                    Text(driverSummary).foregroundStyle(.secondary)
                }
                Spacer(minLength: 16)
                if volumes.driver == .missing {
                    Link(L10n.text("Download driver"), destination: Volumes.releaseURL)
                } else {
                    Button(L10n.text("File System Extensions…"), systemImage: "gearshape") { volumes.openSettings() }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 19)

            Divider()
            if volumes.session == nil {
                ContentUnavailableView(L10n.text("Disk access unavailable"), systemImage: "exclamationmark.triangle",
                                       description: Text(L10n.text("macOS could not start a Disk Arbitration session.")))
            } else if volumes.items.isEmpty {
                ContentUnavailableView(L10n.text("No NTFS volumes"), systemImage: "externaldrive",
                                       description: Text(L10n.text("Connect an external drive with an NTFS partition.")))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(volumes.items) { item in
                            row(item)
                            Divider().padding(.leading, 65)
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 16) {
                Text(footer)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("Format as NTFS…"), action: showFormat)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 13)
        }
    }

    private var driverSummary: String {
        switch volumes.driver {
        case .missing: L10n.text("Writing to NTFS requires TT NTFS Native")
        case .disabled: L10n.text("Enable TT NTFS Native in System Settings")
        case .enabled: L10n.text("TT NTFS Native is enabled")
        case .unknown: L10n.text("TT NTFS Native is installed")
        }
    }

    private var footer: String {
        switch volumes.driver {
        case .missing: L10n.text("Install TT NTFS Native, open it once, then enable its file system extension.")
        case .disabled, .unknown: L10n.text("In System Settings, select By Category, then File System Extensions. Enable the extension and reconnect the drive.")
        case .enabled: L10n.text("Eject the drive in Finder before unplugging it.")
        }
    }

    private func row(_ item: NTFSVolume) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: item.mount?.readOnly == true ? "lock.square" : "externaldrive")
                .font(.system(size: 21))
                .foregroundStyle(volumes.verified.contains(item.id) ? Color.accentColor : .secondary)
                .frame(width: 28, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.headline).lineLimit(1)
                Text(metadata(item)).font(.callout).foregroundStyle(.secondary)
                Text(status(item)).font(.callout.weight(.medium))
                    .foregroundStyle(volumes.verified.contains(item.id) ? Color.accentColor : .primary)
                if let message = volumes.messages[item.id] {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if volumes.busy == item.id {
                ProgressView().controlSize(.small).accessibilityLabel(L10n.text("Working"))
            }
            if item.mount != nil {
                Button(L10n.text("Open in Finder")) { volumes.reveal(item) }
            }
            Menu {
                if let mount = item.mount {
                    if mount.readOnly {
                        Button(L10n.text("Remount")) { run(.mount, on: item) }
                    } else {
                        Button(L10n.text("Verify Write Access")) { run(.verify, on: item) }
                    }
                    Button(L10n.text("Unmount")) { run(.unmount, on: item) }
                } else {
                    Button(L10n.text("Mount")) { run(.mount, on: item) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L10n.text("Volume actions") + ": " + item.name)
            .disabled(volumes.busy != nil)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func status(_ item: NTFSVolume) -> String {
        guard let mount = item.mount else { return L10n.text("Not mounted") }
        if mount.readOnly { return L10n.text("Read-only") }
        return volumes.verified.contains(item.id) ? L10n.text("Read and write verified") : L10n.text("Mounted")
    }

    private func metadata(_ item: NTFSVolume) -> String {
        guard let size = item.size else { return item.device }
        return "\(item.device) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    private func run(_ action: Volumes.Action, on item: NTFSVolume) {
        Task { await volumes.perform(action, on: item) }
    }
}
