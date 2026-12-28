import AppKit

/// One line printed by resource-stats.py.
struct ResourceSample: Decodable {
    struct Processor: Decodable { let percent: Double; let temperature: Double? }
    struct Memory: Decodable { let used: Double; let total: Double }
    struct Network: Decodable { let down: Double; let up: Double }
    struct Disk: Decodable { let mount: String; let used: Double; let free: Double }
    struct Service: Decodable { let name: String; let cpu: Double; let memory: Double }

    let cpu: Processor
    let memory: Memory
    let gpu: Processor?
    let network: Network
    let disks: [Disk]
    let busiest: [Service]
}

/// Streams resource use from one machine over one SSH connection. Nothing runs between stop() and start().
@MainActor
final class ResourceMonitor {
    enum Update { case sample(ResourceSample), unreachable }

    private let script: URL
    private let sshHost: String
    private let onUpdate: (Update) -> Void
    private var process: Process?
    private var timer: Timer?
    private var lastSign = Date()

    init(script: URL, sshHost: String, onUpdate: @escaping (Update) -> Void) {
        self.script = script
        self.sshHost = sshHost
        self.onUpdate = onUpdate
    }

    func start() {
        guard timer == nil else { return }
        connect()
        // Reconnects when the connection drops or goes silent, for example after a sleep.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        disconnect()
    }

    private func check() {
        if process?.isRunning == true, Date().timeIntervalSince(lastSign) < 10 { return }
        onUpdate(.unreachable)
        disconnect()
        connect()
    }

    private func disconnect() {
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }

    private func connect() {
        let ssh = Process()
        let output = Pipe()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6", sshHost, "exec python3 -I -u -"]
        ssh.standardOutput = output
        ssh.standardError = FileHandle.nullDevice
        lastSign = Date()
        do {
            ssh.standardInput = try FileHandle(forReadingFrom: script)
            try ssh.run()
        } catch {
            NSLog("Resource monitor for %@ failed: %@", sshHost, error.localizedDescription)
            return
        }
        process = ssh

        Task { [weak self, sshHost] in
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    let sample = try JSONDecoder().decode(ResourceSample.self, from: Data(line.utf8))
                    guard let self, self.process === ssh else { return }
                    self.lastSign = Date()
                    self.onUpdate(.sample(sample))
                }
            } catch {
                NSLog("Resource monitor for %@ failed: %@", sshHost, error.localizedDescription)
            }
        }
    }
}

/// The section of the popover that shows one machine.
@MainActor
final class ResourceView: NSStackView {
    let machine: Config.Machine
    var openScreenSharing: (URL) -> Void = { _ in }
    private let cpu = MeterRow("CPU", warning: 80, critical: 95)
    private let memory = MeterRow("Memory", warning: 80, critical: 92)
    private let gpu = MeterRow("GPU", warning: 80, critical: 95)
    private let network = TextRow("Network")
    private let disks = NSStackView()
    private let services = NSStackView()
    private let message = NSTextField(labelWithString: "")
    private let readings = NSStackView()

    init(_ machine: Config.Machine) {
        self.machine = machine
        super.init(frame: .zero)
        let title = NSTextField(labelWithString: machine.name)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let header = NSStackView()
        header.addView(title, in: .leading)
        if machine.screenSharing != nil {
            let button = NSButton(title: "Screen sharing", target: self, action: #selector(startScreenSharing))
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.setAccessibilityLabel("Screen sharing with \(machine.name)")
            header.addView(button, in: .trailing)
        }
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor

        for stack in [self, readings, disks, services] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
        }
        addFullWidth([header, message, readings], to: self)
        addFullWidth([cpu, memory, gpu, network, heading("Free storage"), disks, heading("Busiest now"), services], to: readings)
        readings.setCustomSpacing(12, after: network)
        readings.setCustomSpacing(12, after: disks)
        readings.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func startScreenSharing() {
        if let link = machine.screenSharing { openScreenSharing(link) }
    }

    /// Keeps the previous readings on screen, dimmed, until fresh ones arrive.
    func showConnecting() { showMessage("Connecting to \(machine.name)…") }
    func showUnreachable() { showMessage("Can’t reach \(machine.name). Retrying…") }

    private func showMessage(_ text: String) {
        message.stringValue = text
        message.isHidden = false
        readings.alphaValue = 0.4
    }

    func show(_ sample: ResourceSample) {
        message.isHidden = true
        readings.isHidden = false
        readings.alphaValue = 1

        cpu.set(percent: sample.cpu.percent, value: Self.load(sample.cpu))
        memory.set(percent: sample.memory.used / sample.memory.total * 100,
                   value: String(format: "%.1f of %.0f GB", sample.memory.used / 1_073_741_824, sample.memory.total / 1_073_741_824))
        gpu.isHidden = sample.gpu == nil
        if let reading = sample.gpu { gpu.set(percent: reading.percent, value: Self.load(reading)) }
        network.set("↓ \(Self.size(sample.network.down))/s   ↑ \(Self.size(sample.network.up))/s")

        replaceRows(of: disks, with: sample.disks.map { disk in
            let row = MeterRow(diskName(disk.mount), warning: 90, critical: 97)
            row.set(percent: disk.used / (disk.used + disk.free) * 100, value: Self.size(disk.free))
            return row
        })
        replaceRows(of: services, with: sample.busiest.map { service in
            ServiceRow(service.name, cpu: Self.percent(service.cpu), memory: Self.size(service.memory))
        })
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func replaceRows(of stack: NSStackView, with rows: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        addFullWidth(rows, to: stack)
    }

    private func addFullWidth(_ views: [NSView], to stack: NSStackView) {
        for view in views {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private static func load(_ reading: ResourceSample.Processor) -> String {
        guard let temperature = reading.temperature else { return percent(reading.percent) }
        return "\(percent(reading.percent))   \(Int(temperature.rounded())) °C"
    }

    private func diskName(_ mount: String) -> String {
        if let name = machine.diskNames[mount] { return name }
        return mount == "/" ? "System" : URL(fileURLWithPath: mount).lastPathComponent
    }

    private static func percent(_ value: Double) -> String {
        value > 0 && value < 1 ? "<1%" : "\(Int(value.rounded()))%"
    }

    private static func size(_ bytes: Double) -> String {
        var value = bytes / 1000
        for unit in ["KB", "MB", "GB"] {
            if value < 1000 { return String(format: value < 10 && unit != "KB" ? "%.1f %@" : "%.0f %@", value, unit) }
            value /= 1000
        }
        return String(format: "%.1f TB", value)
    }
}

/// A name on the left and a value on the right.
@MainActor
class TextRow: NSView {
    fileprivate let name: NSTextField
    fileprivate let value = NSTextField(labelWithString: "")

    init(_ title: String) {
        name = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = title
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        value.alignment = .right
        for view in [name, value] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor),
            name.topAnchor.constraint(equalTo: topAnchor),
            name.bottomAnchor.constraint(equalTo: bottomAnchor),
            value.trailingAnchor.constraint(equalTo: trailingAnchor),
            value.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            value.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(_ text: String) { value.stringValue = text }
}

/// A text row with processor use in its own column before the memory.
@MainActor
final class ServiceRow: TextRow {
    init(_ title: String, cpu: String, memory: String) {
        super.init(title)
        set(memory)
        let load = NSTextField(labelWithString: cpu)
        load.font = value.font
        load.translatesAutoresizingMaskIntoConstraints = false
        addSubview(load)
        NSLayoutConstraint.activate([
            load.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -62),
            load.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            load.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// A text row with a bar between the name and the value.
@MainActor
final class MeterRow: TextRow {
    private let warning: Double
    private let critical: Double
    private let bar = Bar()

    init(_ title: String, warning: Double, critical: Double) {
        self.warning = warning
        self.critical = critical
        super.init(title)
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 60),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 66),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -98),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 5),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(percent: Double, value text: String) {
        set(text)
        bar.fraction = min(max(percent / 100, 0), 1)
        bar.color = percent >= critical ? .systemRed : percent >= warning ? .systemOrange : .controlAccentColor
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.levelIndicator)
        bar.setAccessibilityLabel("\(name.stringValue), \(Int(percent.rounded()))% used")
    }
}

private final class Bar: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true } }
    var color = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard fraction > 0 else { return }
        var filled = bounds
        filled.size.width = max(bounds.height, bounds.width * fraction)
        color.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
