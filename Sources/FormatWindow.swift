import AppKit
import DiskArbitration
import SwiftUI

@MainActor
final class FormatWindow: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    @objc(formatVolume:userData:error:)
    func formatVolume(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              urls.count == 1, let url = urls.first else {
            error.pointee = L10n.text("Select one external volume.") as NSString
            return
        }
        Task { present(from: url) }
    }

    func present(from url: URL? = nil) {
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let volumes: [FormatTarget]
        if let session = DASessionCreate(kCFAllocatorDefault), let devices = DiskIdentity.mountedDevices() {
            volumes = devices.compactMap { device in
                DADiskCreateFromBSDName(kCFAllocatorDefault, session, device)
                    .flatMap { FormatTarget(disk: $0) }
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } else { volumes = [] }

        let selected = url.flatMap { wanted in volumes.first { $0.mountPath == wanted.standardizedFileURL.path } }
        if url != nil && selected == nil {
            let alert = NSAlert()
            alert.messageText = L10n.text("This volume cannot be formatted as NTFS")
            alert.informativeText = L10n.text("Select a mounted external volume on a Microsoft Basic Data or Windows_NTFS partition.")
            NSApp.activate()
            alert.runModal()
            return
        }

        let content = FormatView(volumes: selected.map { [$0] } ?? volumes, selected: selected) { [weak self] in
            self?.window?.close()
            self?.window = nil
        }
        let panel = NSWindow(contentViewController: NSHostingController(rootView: content))
        panel.title = L10n.text("Format as NTFS")
        panel.styleMask = [.titled]
        panel.isReleasedWhenClosed = false
        panel.center()
        window = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct FormatView: View {
    let volumes: [FormatTarget]
    let dismiss: () -> Void
    @State private var selectedID: UInt64?
    @State private var label: String
    @State private var confirming = false
    @State private var working = false
    @State private var result: String?
    @State private var completed = false

    init(volumes: [FormatTarget], selected: FormatTarget?, dismiss: @escaping () -> Void) {
        self.volumes = volumes
        self.dismiss = dismiss
        _selectedID = State(initialValue: selected?.id)
        let name = selected?.name ?? "NTFS"
        _label = State(initialValue: FormatTarget.validLabel(name) ? name : "NTFS")
    }

    private var selected: FormatTarget? { volumes.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if volumes.isEmpty {
                Text(L10n.text("Connect an external drive with a Microsoft Basic Data or Windows_NTFS partition."))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Picker(L10n.text("Volume"), selection: $selectedID) {
                        Text(L10n.text("Select an external volume")).tag(nil as UInt64?)
                        ForEach(volumes) { volume in
                            Text("\(volume.name) · \(volume.device) · \(size(volume))").tag(Optional(volume.id))
                        }
                    }
                    TextField(L10n.text("New volume name"), text: $label)
                    if !FormatTarget.validLabel(label) {
                        Text(L10n.text("Enter a name of up to 32 UTF-16 units without control characters."))
                            .foregroundStyle(.secondary)
                    }
                    Text(L10n.text("Formatting erases all data on the selected partition."))
                        .foregroundStyle(.secondary)
                }
                .disabled(working || completed)
            }

            if let result {
                Text(result).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                if working { ProgressView().controlSize(.small).accessibilityLabel(L10n.text("Formatting")) }
                Spacer()
                Button(completed || volumes.isEmpty ? L10n.text("Done") : L10n.text("Close"), action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                if !volumes.isEmpty && !completed {
                    Button(L10n.text("Erase…"), role: .destructive) { confirming = true }
                        .disabled(selected == nil || !FormatTarget.validLabel(label) || working)
                }
            }
        }
        .padding(24)
        .frame(width: 540)
        .alert(L10n.text("Erase the selected partition?"), isPresented: $confirming, presenting: selected) { volume in
            Button(L10n.text("Erase and Format"), role: .destructive) {
                let requestedLabel = label.precomposedStringWithCanonicalMapping
                Task { await format(volume, label: requestedLabel) }
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { volume in
            Text("\(volume.name) (\(volume.device), \(size(volume)))\n\n" +
                 L10n.text("All data on this partition will be erased. Formatting a physical drive requires administrator approval."))
        }
    }

    private func size(_ volume: FormatTarget) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: volume.bytes), countStyle: .file)
    }

    private func format(_ volume: FormatTarget, label: String) async {
        guard !working else { return }
        working = true
        result = nil
        defer { working = false }
        guard let formatter = Bundle.main.url(forAuxiliaryExecutable: "NTFSFormatHelper") else {
            result = L10n.text("The formatting helper is missing.")
            return
        }
        let outcome = await Task.detached(priority: .userInitiated) {
            FormatRunner.run(formatter: formatter, volume: volume, label: label)
        }.value
        completed = outcome == nil
        result = outcome ?? L10n.text("Formatted as NTFS. Eject and reconnect the drive to refresh the volume in Finder.")
    }

}
