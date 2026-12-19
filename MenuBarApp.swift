import AppKit
import Foundation

final class DisplayRowView: NSView {
    let record: DisplayRecord
    private let toggleSwitch = NSSwitch()
    private let onToggle: (DisplayRecord, Bool, @escaping (Bool) -> Void) -> Void

    init(
        record: DisplayRecord,
        width: CGFloat = 290,
        onToggle: @escaping (DisplayRecord, Bool, @escaping (Bool) -> Void) -> Void
    ) {
        self.record = record
        self.onToggle = onToggle
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 48))

        let titleLabel = NSTextField(labelWithString: record.name)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let kindText = record.isBuiltin ? "內建螢幕" : "外接螢幕"
        let stateText: String
        if !record.isEnabled {
            stateText = "已軟斷線"
        } else if record.isAsleep {
            stateText = "休眠中"
        } else if let targetID = record.mirroredOfID {
            stateText = "鏡像中 (→ ID \(targetID))"
        } else {
            stateText = "已連接"
        }
        let subtitleLabel = NSTextField(labelWithString: "ID \(record.displayID) · \(kindText) · \(stateText)")
        subtitleLabel.font = NSFont.systemFont(ofSize: 11)
        subtitleLabel.textColor = record.isEnabled ? .secondaryLabelColor : .systemOrange
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.state = record.isEnabled ? .on : .off
        toggleSwitch.target = self
        toggleSwitch.action = #selector(switchChanged(_:))
        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggleSwitch.leadingAnchor, constant: -10),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggleSwitch.leadingAnchor, constant: -10),

            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func switchChanged(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        onToggle(record, desired) { [weak self] success in
            guard let self = self else { return }
            if !success {
                self.toggleSwitch.state = desired ? .off : .on
            }
        }
    }
}

final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var distributedObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "DisplayToggle") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "螢幕"
            }
            button.toolTip = "DisplayToggle — 切換螢幕開/關"
        }

        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: .displayToggleStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildMenu()
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildMenu()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let header = NSMenuItem(title: "螢幕開關", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let displays = DisplayManager.shared.listDisplays(persist: true)
        if displays.isEmpty {
            let empty = NSMenuItem(title: "找不到螢幕", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for record in displays {
                let item = NSMenuItem()
                let row = DisplayRowView(record: record) { [weak self] target, desired, completion in
                    self?.handleToggle(target: target, enabled: desired, completion: completion)
                }
                item.view = row
                menu.addItem(item)
            }
        }

        menu.addItem(NSMenuItem.separator())

        let redetectItem = NSMenuItem(title: "重新偵測螢幕", action: #selector(redetectDisplays), keyEquivalent: "r")
        redetectItem.target = self
        menu.addItem(redetectItem)

        let reconnectAllItem = NSMenuItem(title: "全部開啟", action: #selector(reconnectAllDisplays), keyEquivalent: "a")
        reconnectAllItem.target = self
        menu.addItem(reconnectAllItem)

        let cliStatus = currentCLIInstallPath()
        let cliTitle = cliStatus != nil ? "重新安裝 CLI 指令…" : "安裝 CLI 指令…"
        let installCLIItem = NSMenuItem(title: cliTitle, action: #selector(installCLI), keyEquivalent: "")
        installCLIItem.target = self
        installCLIItem.toolTip = cliStatus.map { "目前已安裝於 \($0)" } ?? "建立 displaytoggle 指令到 PATH"
        menu.addItem(installCLIItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "結束 DisplayToggle", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func handleToggle(target: DisplayRecord, enabled: Bool, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try DisplayManager.shared.setDisplayEnabled(target, enabled: enabled, force: false)
                DispatchQueue.main.async {
                    completion(true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        self?.rebuildMenu()
                    }
                }
            } catch DisplayToggleError.refusedBuiltinDisplay(let name) {
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.confirmDangerousAction(
                        title: "確定要關閉內建螢幕「\(name)」嗎？",
                        message: "關閉 MacBook / iMac 內建螢幕後，可能需要蓋上再打開螢幕蓋或重新開機才能恢復畫面。"
                    ) {
                        self.forceToggle(target: target, enabled: enabled, completion: completion)
                    } else {
                        completion(false)
                    }
                }
            } catch DisplayToggleError.refusedLastActiveDisplay(let name) {
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.confirmDangerousAction(
                        title: "確定要關閉最後一個螢幕「\(name)」嗎？",
                        message: "這會讓目前所有畫面變黑，之後需要透過 SSH、CLI 或重新連接線材來恢復。"
                    ) {
                        self.forceToggle(target: target, enabled: enabled, completion: completion)
                    } else {
                        completion(false)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.showError(error.localizedDescription)
                    completion(false)
                }
            }
        }
    }

    private func forceToggle(target: DisplayRecord, enabled: Bool, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try DisplayManager.shared.setDisplayEnabled(target, enabled: enabled, force: true)
                DispatchQueue.main.async {
                    completion(true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        self?.rebuildMenu()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.showError(error.localizedDescription)
                    completion(false)
                }
            }
        }
    }

    private func confirmDangerousAction(title: String, message: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "仍然關閉")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func showError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "操作失敗"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func redetectDisplays() {
        SkyLightBridge.shared.triggerRedetect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.rebuildMenu()
        }
    }

    @objc private func reconnectAllDisplays() {
        let errors = DisplayManager.shared.reconnectAll()
        if !errors.isEmpty {
            showError(errors.joined(separator: "\n"))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.rebuildMenu()
        }
    }

    private func currentCLIInstallPath() -> String? {
        guard let execPath = Bundle.main.executableURL?.path else { return nil }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = ["/usr/local/bin/displaytoggle", "\(home)/.local/bin/displaytoggle"]
        for path in candidates {
            if let dest = try? fm.destinationOfSymbolicLink(atPath: path), dest == execPath {
                return path
            }
        }
        return nil
    }

    private func shellSingleQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func appleScriptQuote(_ value: String) -> String {
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    @objc private func installCLI() {
        guard let execPath = Bundle.main.executableURL?.path else {
            showError("找不到 App 執行檔路徑。")
            return
        }

        let systemDir = "/usr/local/bin"
        let systemTarget = "\(systemDir)/displaytoggle"
        let fm = FileManager.default

        // 如果 /usr/local/bin 可直接寫入，就直接建立 symlink
        if fm.isWritableFile(atPath: systemDir) {
            do {
                if fm.fileExists(atPath: systemTarget) || (try? fm.destinationOfSymbolicLink(atPath: systemTarget)) != nil {
                    try fm.removeItem(atPath: systemTarget)
                }
                try fm.createSymbolicLink(atPath: systemTarget, withDestinationPath: execPath)
                showInfo(title: "CLI 安裝完成", message: "已安裝至 \(systemTarget)\n現在可以在終端機直接使用：displaytoggle list")
                rebuildMenu()
                return
            } catch {
                showError("安裝失敗：\(error.localizedDescription)")
                return
            }
        }

        // 否則讓使用者選擇要提權安裝到 /usr/local/bin 或免密碼安裝到 ~/.local/bin
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "安裝 CLI 指令 (displaytoggle)"
        alert.informativeText = "選擇要建立符號連結的位置：\n• /usr/local/bin（建議，直接支援終端機，需要輸入系統密碼）\n• ~/.local/bin（免密碼，需確認 ~/.local/bin 已在 PATH 中）"
        alert.addButton(withTitle: "安裝至 /usr/local/bin")
        alert.addButton(withTitle: "安裝至 ~/.local/bin")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            installCLIToSystem(execPath: execPath, targetDir: systemDir, targetPath: systemTarget)
        } else if response == .alertSecondButtonReturn {
            installCLIToUserLocal(execPath: execPath)
        }
    }

    private func installCLIToSystem(execPath: String, targetDir: String, targetPath: String) {
        let shellCmd = "mkdir -p \(shellSingleQuote(targetDir)) && ln -sf \(shellSingleQuote(execPath)) \(shellSingleQuote(targetPath))"
        let scriptSource = "do shell script \"\(appleScriptQuote(shellCmd))\" with administrator privileges"

        var errorDict: NSDictionary?
        let script = NSAppleScript(source: scriptSource)
        script?.executeAndReturnError(&errorDict)

        if let err = errorDict {
            // -128 代表使用者在密碼框按了取消，不顯示錯誤
            if let num = err[NSAppleScript.errorNumber] as? Int, num == -128 {
                return
            }
            let msg = (err[NSAppleScript.errorMessage] as? String) ?? "未知錯誤"
            showError("安裝至 /usr/local/bin 失敗：\(msg)")
            return
        }

        showInfo(title: "CLI 安裝完成", message: "已安裝至 \(targetPath)\n現在可以在終端機直接使用：displaytoggle list")
        rebuildMenu()
    }

    private func installCLIToUserLocal(execPath: String) {
        let fm = FileManager.default
        let userDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
        let targetPath = userDir.appendingPathComponent("displaytoggle").path
        do {
            try fm.createDirectory(at: userDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: targetPath) || (try? fm.destinationOfSymbolicLink(atPath: targetPath)) != nil {
                try fm.removeItem(atPath: targetPath)
            }
            try fm.createSymbolicLink(atPath: targetPath, withDestinationPath: execPath)

            let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
            let inPath = pathEnv.split(separator: ":").contains { String($0) == userDir.path }
            let extra = inPath ? "現在可以直接使用：displaytoggle list" : "請在 ~/.zshrc 加入：\nexport PATH=\"$HOME/.local/bin:$PATH\""
            showInfo(title: "CLI 安裝完成", message: "已安裝至 \(targetPath)\n\(extra)")
            rebuildMenu()
        } catch {
            showError("安裝至 ~/.local/bin 失敗：\(error.localizedDescription)")
        }
    }

    private func showInfo(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
