import AppKit
import Darwin

/// The settings in config.json, which build.sh copies into the app.
struct Config: Decodable {
    /// A machine whose resource use is shown.
    struct Machine: Decodable {
        let name: String
        let sshHost: String
        let diskNames: [String: String]
        /// The link that opens screen sharing. Without it there is no button.
        let screenSharing: URL?
    }

    let displayProbeAddress: String
    let machines: [Machine]

    static let shared: Config = {
        guard let url = Bundle.main.url(forResource: "config", withExtension: "json") else {
            fatalError("config.json is missing from the app")
        }
        do {
            return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
        } catch {
            fatalError("config.json cannot be read: \(error)")
        }
    }()
}

private enum Sharing {
    static func command(_ action: String) -> Bool {
        guard let script = Bundle.main.url(forResource: "mac-sharing", withExtension: "sh") else {
            return false
        }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, action]
        process.standardOutput = output
        process.standardError = output

        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                NSLog("Omarchy sharing %@ failed: %@", action, String(decoding: data, as: UTF8.self))
                return false
            }
            return true
        } catch {
            NSLog("Omarchy sharing %@ failed: %@", action, error.localizedDescription)
            return false
        }
    }

    static func displayReady() -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(44771).bigEndian
        guard inet_pton(AF_INET, Config.shared.displayProbeAddress, &address.sin_addr) == 1 else { return false }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return false }
        let probe = Array("display-v1 probe".utf8)
        guard probe.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == probe.count else {
            return false
        }
        var pollDescriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&pollDescriptor, 1, 900) == 1, pollDescriptor.revents & Int16(POLLIN) != 0 else {
            return false
        }
        var response = [UInt8](repeating: 0, count: 32)
        let length = response.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        return length > 0 && String(decoding: response.prefix(length), as: UTF8.self) == "display-v1 ready"
    }
}

@MainActor
final class MenuBar: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let toggle = NSSegmentedControl(labels: ["Off", "On"], trackingMode: .selectOne, target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "Choose On or Off to apply sharing settings.")
    private let work = DispatchQueue(label: "local.omarchy-sharing.controls", qos: .userInitiated)
    private let preference = "SharingRequested"
    private var requested: Bool?
    private var applied: Bool?
    private var busy = false
    private var retryAfter = Date.distantPast
    private var timer: Timer?
    private let container = NSView()
    private let resources = Config.shared.machines.map { ResourceView($0) }
    private var monitors: [ResourceMonitor] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        configure()
        requested = UserDefaults.standard.object(forKey: preference) as? Bool
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func configure() {
        if let button = item.button {
            if let logoURL = Bundle.main.url(forResource: "omarchy-logo", withExtension: "svg"),
               let logo = NSImage(contentsOf: logoURL) {
                logo.size = NSSize(width: 15, height: 15)
                logo.isTemplate = true
                logo.accessibilityDescription = "Omarchy Sharing"
                button.image = logo
            } else {
                button.title = "O"
            }
            button.toolTip = "Omarchy Sharing"
            button.target = self
            button.action = #selector(showPopover)
        }

        let title = NSTextField(labelWithString: "Omarchy Sharing")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        toggle.selectedSegment = -1
        toggle.setAccessibilityLabel("Omarchy Sharing")
        toggle.target = self
        toggle.action = #selector(changeSharing)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let header = NSStackView()
        header.addView(title, in: .leading)
        header.addView(toggle, in: .trailing)

        let separator = NSBox()
        separator.boxType = .separator

        let machines = NSStackView()
        machines.alignment = .top
        machines.spacing = 27
        for view in resources {
            view.openScreenSharing = { [weak self] link in
                self?.popover.performClose(nil)
                NSWorkspace.shared.open(link)
            }
            machines.addArrangedSubview(view)
            view.widthAnchor.constraint(equalToConstant: 274).isActive = true
        }

        let stack = NSStackView(views: [header, status, separator, machines])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(stack)
        // As a view inside the row, a divider keeps the row from growing when readings arrive.
        for view in resources.dropFirst() {
            let divider = NSBox()
            divider.boxType = .separator
            divider.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(divider)
            NSLayoutConstraint.activate([
                divider.widthAnchor.constraint(equalToConstant: 1),
                divider.trailingAnchor.constraint(equalTo: view.leadingAnchor, constant: -13),
                divider.topAnchor.constraint(equalTo: machines.topAnchor),
                divider.bottomAnchor.constraint(equalTo: machines.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 13),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -13),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -13),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
            machines.widthAnchor.constraint(equalTo: stack.widthAnchor),
            toggle.widthAnchor.constraint(equalToConstant: 120),
        ])
        let controller = NSViewController()
        controller.view = container
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self

        if let script = Bundle.main.url(forResource: "resource-stats", withExtension: "py") {
            monitors = resources.map { view in
                ResourceMonitor(script: script, sshHost: view.machine.sshHost) { [weak self] update in
                    switch update {
                    case .sample(let sample): view.show(sample)
                    case .unreachable: view.showUnreachable()
                    }
                    self?.fitPopover()
                }
            }
        }
    }

    private func fitPopover() {
        container.layoutSubtreeIfNeeded()
        status.preferredMaxLayoutWidth = status.frame.width
        let size = container.fittingSize
        if popover.contentSize != size { popover.contentSize = size }
    }

    // The monitors run only while the popover is open.
    func popoverWillShow(_ notification: Notification) {
        resources.forEach { $0.showConnecting() }
        monitors.forEach { $0.start() }
    }

    func popoverDidClose(_ notification: Notification) {
        monitors.forEach { $0.stop() }
    }

    @objc private func showPopover() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            fitPopover()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    @objc private func changeSharing() {
        requested = toggle.selectedSegment == 1
        UserDefaults.standard.set(requested == true, forKey: preference)
        retryAfter = .distantPast
        refresh()
    }

    private func refresh() {
        guard let requested, !busy else { return }
        toggle.selectedSegment = requested ? 1 : 0

        if requested != applied {
            guard Date() >= retryAfter else { return }
            busy = true
            toggle.isEnabled = false
            status.stringValue = requested ? "Turning sharing on…" : "Turning sharing off…"
            work.async {
                if requested { _ = Sharing.command("input-off") }
                let success = Sharing.command(requested ? "on" : "off")
                DispatchQueue.main.async {
                    self.busy = false
                    self.toggle.isEnabled = true
                    if success {
                        self.applied = requested
                        self.status.stringValue = requested ? "Checking Omarchy’s display…" : "Sharing is off."
                        self.refresh()
                    } else {
                        self.applied = nil
                        self.retryAfter = Date().addingTimeInterval(10)
                        self.status.stringValue = requested
                            ? "Couldn’t turn on sharing. Retrying…"
                            : "Couldn’t finish turning off sharing. Retrying…"
                    }
                }
            }
        } else if requested {
            busy = true
            work.async {
                let ready = Sharing.displayReady()
                let success = Sharing.command(ready ? "input-on" : "input-off")
                DispatchQueue.main.async {
                    self.busy = false
                    if !success {
                        self.status.stringValue = "Couldn’t update mouse and keyboard sharing."
                    } else {
                        self.status.stringValue = ready ? "Sharing is on." : "On. Mouse and keyboard are waiting for an Omarchy display."
                    }
                    self.refreshIfChanged()
                }
            }
        }
    }

    private func refreshIfChanged() {
        if requested != applied { refresh() }
    }
}

@main
enum OmarchySharingApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let menuBar = MenuBar()
        app.delegate = menuBar
        app.run()
    }
}
