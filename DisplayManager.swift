import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

extension Notification.Name {
    static let displayToggleStateChanged = Notification.Name("com.local.displaytoggle.stateChanged")
}

struct DisplayRecord: Codable, Equatable {
    var displayID: CGDirectDisplayID
    var uuid: String?
    var name: String
    var isBuiltin: Bool
    var isEnabled: Bool
    var isAsleep: Bool
    var appDisconnected: Bool
    var lastSeen: TimeInterval
    var mirroredOfID: CGDirectDisplayID?

    init(
        displayID: CGDirectDisplayID,
        uuid: String?,
        name: String,
        isBuiltin: Bool,
        isEnabled: Bool,
        isAsleep: Bool = false,
        appDisconnected: Bool,
        lastSeen: TimeInterval,
        mirroredOfID: CGDirectDisplayID?
    ) {
        self.displayID = displayID
        self.uuid = uuid
        self.name = name
        self.isBuiltin = isBuiltin
        self.isEnabled = isEnabled
        self.isAsleep = isAsleep
        self.appDisconnected = appDisconnected
        self.lastSeen = lastSeen
        self.mirroredOfID = mirroredOfID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.displayID = try container.decode(CGDirectDisplayID.self, forKey: .displayID)
        self.uuid = try container.decodeIfPresent(String.self, forKey: .uuid)
        self.name = try container.decode(String.self, forKey: .name)
        self.isBuiltin = try container.decode(Bool.self, forKey: .isBuiltin)
        self.isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        self.isAsleep = try container.decodeIfPresent(Bool.self, forKey: .isAsleep) ?? false
        self.appDisconnected = try container.decode(Bool.self, forKey: .appDisconnected)
        self.lastSeen = try container.decode(TimeInterval.self, forKey: .lastSeen)
        self.mirroredOfID = try container.decodeIfPresent(CGDirectDisplayID.self, forKey: .mirroredOfID)
    }
}

enum DisplayToggleError: LocalizedError {
    case skyLightUnavailable
    case displayNotFound(String)
    case ambiguousTarget
    case refusedBuiltinDisplay(String)
    case refusedLastActiveDisplay(String)
    case configurationFailed(stage: String, code: Int32)
    case displayDroppedInClamshell(String)
    case sleepCommandFailed(String)

    var isRetryableCGError: Bool {
        switch self {
        case .configurationFailed(_, let code):
            // 1004: kCGErrorCannotComplete
            // 1014: SkyLight 等待前一次顯示重組逾時（常見於休眠中或熱插拔切換中）
            return code == CGError.cannotComplete.rawValue || code == 1014
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .skyLightUnavailable:
            return "無法載入 SkyLight.framework 的 CGSConfigureDisplayEnabled"
        case .displayNotFound(let query):
            return "找不到符合的螢幕：\(query)"
        case .ambiguousTarget:
            return "有多個螢幕，請指定 ID、名稱或 UUID（可先執行 displaytoggle list）"
        case .refusedBuiltinDisplay(let name):
            return "已阻擋關閉內建螢幕「\(name)」（避免無法恢復畫面）。如確定要關閉請加上 --force"
        case .refusedLastActiveDisplay(let name):
            return "已阻擋關閉最後一個啟用中的螢幕「\(name)」。如確定要關閉請加上 --force"
        case .displayDroppedInClamshell(let name):
            return "無法透過軟體重新開啟「\(name)」：macOS WindowServer 已完全移除此螢幕（error 1001，常見於闔蓋軟斷線最後一台外接螢幕後）。請先重插螢幕線材或打開筆電蓋子讓系統重新偵測"
        case .sleepCommandFailed(let detail):
            return "無法關閉顯示器（休眠）：\(detail)"
        case .configurationFailed(let stage, let code):
            if code == 1014 {
                return "顯示設定失敗：\(stage) error 1014（WindowServer 顯示組態逾時，可能處於休眠或等待前一次重組完成）"
            }
            return "顯示設定失敗：\(stage) error \(code)"
        }
    }
}

final class SkyLightBridge {
    typealias CGSConfigureDisplayEnabledFn = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> CGError
    typealias SLSDetectDisplaysFn = @convention(c) () -> Void
    typealias SLSCopyDisplayInfoDictionaryFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    static let shared = SkyLightBridge()

    private let handle: UnsafeMutableRawPointer?
    let configureDisplayEnabled: CGSConfigureDisplayEnabledFn?
    let detectDisplays: SLSDetectDisplaysFn?
    let copyDisplayInfoDictionary: SLSCopyDisplayInfoDictionaryFn?

    private init() {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        self.handle = dlopen(path, RTLD_LAZY)
        if let handle = self.handle {
            if let sym = dlsym(handle, "CGSConfigureDisplayEnabled") {
                self.configureDisplayEnabled = unsafeBitCast(sym, to: CGSConfigureDisplayEnabledFn.self)
            } else {
                self.configureDisplayEnabled = nil
            }
            if let sym = dlsym(handle, "SLSDetectDisplays") {
                self.detectDisplays = unsafeBitCast(sym, to: SLSDetectDisplaysFn.self)
            } else {
                self.detectDisplays = nil
            }
            if let sym = dlsym(handle, "SLSCopyDisplayInfoDictionary") {
                self.copyDisplayInfoDictionary = unsafeBitCast(sym, to: SLSCopyDisplayInfoDictionaryFn.self)
            } else {
                self.copyDisplayInfoDictionary = nil
            }
        } else {
            self.configureDisplayEnabled = nil
            self.detectDisplays = nil
            self.copyDisplayInfoDictionary = nil
        }
    }

    func productName(for displayID: CGDirectDisplayID) -> String? {
        guard let fn = copyDisplayInfoDictionary,
              let dict = fn(displayID)?.takeRetainedValue() as? [String: Any],
              let names = dict["DisplayProductName"] as? [String: String] else {
            return nil
        }
        for key in ["zh_TW", "en_US", "en"] {
            if let val = names[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                return val
            }
        }
        return names.values.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 偵測 macOS 在闔蓋（clamshell）軟斷線最後一台外接螢幕後自動建立的虛擬無頭螢幕
    /// （例如 Virtual-5 / kCGDisplayIsVirtualDevice = 1 / vendor='unkn', product='virt'）。
    func isVirtualDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsOnline(displayID) == 1 else {
            return false
        }
        if let fn = copyDisplayInfoDictionary,
           let dict = fn(displayID)?.takeRetainedValue() as? [String: Any] {
            if let num = dict["kCGDisplayIsVirtualDevice"] as? NSNumber, num.boolValue {
                return true
            }
            if let caName = dict["CGDisplayCADeviceName"] as? String, caName.hasPrefix("Virtual-") {
                return true
            }
        }
        // 'unkn' (0x756e6b6e) / 'virt' (0x76697274)
        return CGDisplayVendorNumber(displayID) == 0x756e6b6e && CGDisplayModelNumber(displayID) == 0x76697274
    }

    private func configureMirror(_ displayID: CGDirectDisplayID, mirrorOf target: CGDirectDisplayID) throws {
        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let config = configRef else {
            throw DisplayToggleError.configurationFailed(stage: "CGBeginDisplayConfiguration (mirror)", code: beginErr.rawValue)
        }

        let mirrorErr = CGConfigureDisplayMirrorOfDisplay(config, displayID, target)
        if mirrorErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayToggleError.configurationFailed(stage: "CGConfigureDisplayMirrorOfDisplay", code: mirrorErr.rawValue)
        }

        let completeErr = CGCompleteDisplayConfiguration(config, .permanently)
        if completeErr != .success {
            throw DisplayToggleError.configurationFailed(stage: "CGCompleteDisplayConfiguration (mirror)", code: completeErr.rawValue)
        }
    }

    func setDisplayEnabled(_ displayID: CGDirectDisplayID, enabled: Bool, unmirrorFirst: Bool = false, mirrorTarget: CGDirectDisplayID? = nil) throws {
        guard let fn = configureDisplayEnabled else {
            throw DisplayToggleError.skyLightUnavailable
        }

        // macOS WindowServer 不允許在同一筆交易內同時變更 enable 與 mirror（會回傳 1001）
        if !enabled && unmirrorFirst {
            try? configureMirror(displayID, mirrorOf: kCGNullDirectDisplay)
        }

        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let config = configRef else {
            throw DisplayToggleError.configurationFailed(stage: "CGBeginDisplayConfiguration", code: beginErr.rawValue)
        }

        let cfgErr = fn(config, displayID, enabled)
        if cfgErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayToggleError.configurationFailed(stage: "CGSConfigureDisplayEnabled", code: cfgErr.rawValue)
        }

        let completeErr = CGCompleteDisplayConfiguration(config, .permanently)
        if completeErr != .success {
            throw DisplayToggleError.configurationFailed(stage: "CGCompleteDisplayConfiguration", code: completeErr.rawValue)
        }

        if enabled, let target = mirrorTarget, target != kCGNullDirectDisplay, target != displayID {
            try? configureMirror(displayID, mirrorOf: target)
        }
    }

    func triggerRedetect() {
        detectDisplays?()
    }
}

final class DisplayManager {
    static let shared = DisplayManager()

    private let stateURL: URL

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent(".config/displaytoggle", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("state.json")
    }

    private func loadSavedRecords() -> [DisplayRecord] {
        guard let data = try? Data(contentsOf: stateURL),
              let records = try? JSONDecoder().decode([DisplayRecord].self, from: data) else {
            return []
        }
        return records
    }

    private func saveRecords(_ records: [DisplayRecord]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(records) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func notifyStateChanged() {
        DistributedNotificationCenter.default().postNotificationName(
            .displayToggleStateChanged,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func uuidString(for displayID: CGDirectDisplayID) -> String? {
        guard let unmanaged = CGDisplayCreateUUIDFromDisplayID(displayID) else {
            return nil
        }
        let cfUUID = unmanaged.takeRetainedValue()
        return CFUUIDCreateString(nil, cfUUID) as String?
    }

    private func screenNamesByID() -> [CGDirectDisplayID: String] {
        var names: [CGDirectDisplayID: String] = [:]
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[key] as? NSNumber {
                let localized = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !localized.isEmpty {
                    names[CGDirectDisplayID(num.uint32Value)] = localized
                }
            }
        }
        return names
    }

    private func currentOnlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else {
            return []
        }
        return Array(ids.prefix(Int(count)))
    }

    /// 排除 macOS 在闔蓋軟斷線時產生的虛擬無頭占位螢幕。
    private func realOnlineDisplayIDs() -> [CGDirectDisplayID] {
        return currentOnlineDisplayIDs().filter { !SkyLightBridge.shared.isVirtualDisplay($0) }
    }

    /// 透過 CoreGraphics 回傳的 boolean_t 判斷是否為真（無效/離線 ID 會回傳 -1，不可用 != 0）。
    private func isCGDisplayTrue(_ value: boolean_t) -> Bool {
        return value == 1
    }

    /// 判斷 MacBook 是否處於闔蓋（clamshell）模式。
    func isClamshellClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        if let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool {
            return prop
        }
        return false
    }

    private func isDisplaySubsystemAsleep() -> Bool {
        let onlineIDs = realOnlineDisplayIDs()
        if onlineIDs.isEmpty {
            return false
        }
        if onlineIDs.contains(where: { isCGDisplayTrue(CGDisplayIsAsleep($0)) }) {
            return true
        }
        return !onlineIDs.contains(where: { isCGDisplayTrue(CGDisplayIsActive($0)) })
    }

    private func isOnlineDisplayAwakeAndEnabled(_ id: CGDirectDisplayID) -> Bool {
        guard isCGDisplayTrue(CGDisplayIsOnline(id)), !isCGDisplayTrue(CGDisplayIsAsleep(id)) else {
            return false
        }
        return isCGDisplayTrue(CGDisplayIsActive(id)) || CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
    }

    private func liveDisplayID(for target: DisplayRecord) -> CGDirectDisplayID? {
        let onlineIDs = realOnlineDisplayIDs()
        if let uuidStr = target.uuid, !uuidStr.isEmpty {
            if let match = onlineIDs.first(where: { uuidString(for: $0) == uuidStr }) {
                return match
            }
            if let cfUUID = CFUUIDCreateFromString(nil, uuidStr as CFString) {
                let id = CGDisplayGetDisplayIDFromUUID(cfUUID)
                if id != kCGNullDirectDisplay && isCGDisplayTrue(CGDisplayIsOnline(id)) && !SkyLightBridge.shared.isVirtualDisplay(id) {
                    return id
                }
            }
            return nil
        }
        if onlineIDs.contains(target.displayID) {
            return target.displayID
        }
        return nil
    }

    private func recordsMatch(_ a: DisplayRecord, _ b: DisplayRecord) -> Bool {
        if let au = a.uuid, !au.isEmpty, let bu = b.uuid, !bu.isEmpty {
            return au == bu
        }
        return a.displayID == b.displayID
    }

    private func findMatchingDisplay(for target: DisplayRecord, in displays: [DisplayRecord]) -> DisplayRecord? {
        if let uuid = target.uuid, !uuid.isEmpty,
           let match = displays.first(where: { $0.uuid == uuid }) {
            return match
        }
        return displays.first(where: { $0.displayID == target.displayID })
    }

    /// 觸發 SLSDetectDisplays 並等候目標螢幕重新出現在 online list 中（常用於闔蓋模式下重新開啟已軟斷線的外接螢幕）。
    private func redetectAndWait(for target: DisplayRecord, timeout: TimeInterval = 2.5) -> CGDirectDisplayID? {
        SkyLightBridge.shared.triggerRedetect()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let liveID = liveDisplayID(for: target) {
                return liveID
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return liveDisplayID(for: target)
    }

    /// 透過 IOKit 宣告使用者活動來喚醒休眠中的顯示子系統，避免 WindowServer 在非喚醒狀態下
    /// 拒絕/延後處理顯示組態而回傳 CGCompleteDisplayConfiguration error 1014。
    /// 回傳建立的 IOPMAssertionID（呼叫端應於操作完成後釋放）。
    @discardableResult
    private func wakeDisplaysAndWait(for target: DisplayRecord? = nil, timeout: TimeInterval = 3.5) -> IOPMAssertionID {
        var assertionID: IOPMAssertionID = 0
        let err = IOPMAssertionDeclareUserActivity(
            "DisplayToggle wake display" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        guard err == kIOReturnSuccess else {
            return 0
        }

        let deadline = Date().addingTimeInterval(timeout)
        var awakeSince: Date?

        while Date() < deadline {
            if let target = target, let liveID = liveDisplayID(for: target), isOnlineDisplayAwakeAndEnabled(liveID) {
                break
            }

            if !isDisplaySubsystemAsleep() {
                let now = Date()
                if awakeSince == nil {
                    awakeSince = now
                }
                // 喚醒後可能短暫出現虛擬無頭螢幕（外接螢幕 DP/USB-C 尚未完成訓練），
                // 等候足夠時間讓延後熱插拔完成，若目標本身已被軟斷線則在 settle 後繼續執行。
                let settleDuration: TimeInterval = (target == nil) ? 0.8 : 1.5
                if let start = awakeSince, now.timeIntervalSince(start) >= settleDuration {
                    break
                }
            } else {
                awakeSince = nil
            }

            Thread.sleep(forTimeInterval: 0.1)
        }

        return assertionID
    }

    /// 取得目前所有線上螢幕與先前被軟斷線記住的螢幕（memento）。
    func listDisplays(persist: Bool = true) -> [DisplayRecord] {
        let now = Date().timeIntervalSince1970
        let saved = loadSavedRecords()
        let namesMap = screenNamesByID()
        let allOnlineIDs = currentOnlineDisplayIDs()
        var virtualKeys: Set<String> = []
        var onlineIDs: [CGDirectDisplayID] = []

        var mergedByKey: [String: DisplayRecord] = [:]
        var orderedKeys: [String] = []

        func keyFor(uuid: String?, id: CGDirectDisplayID) -> String {
            if let uuid = uuid, !uuid.isEmpty { return "uuid:\(uuid)" }
            return "id:\(id)"
        }

        for id in allOnlineIDs {
            if SkyLightBridge.shared.isVirtualDisplay(id) {
                let uuid = uuidString(for: id)
                virtualKeys.insert(keyFor(uuid: uuid, id: id))
            } else {
                onlineIDs.append(id)
            }
        }

        // 先放入目前系統看得到的實體螢幕
        for id in onlineIDs {
            let uuid = uuidString(for: id)
            let isBuiltin = isCGDisplayTrue(CGDisplayIsBuiltin(id))
            let isOnline = isCGDisplayTrue(CGDisplayIsOnline(id))
            let isActive = isCGDisplayTrue(CGDisplayIsActive(id))
            let isAsleep = isCGDisplayTrue(CGDisplayIsAsleep(id))
            let mirrorTarget = CGDisplayMirrorsDisplay(id)
            let isMirroredSlave = (mirrorTarget != kCGNullDirectDisplay)
            let isEnabled = isActive || (isOnline && (isMirroredSlave || isAsleep))
            let name = namesMap[id]
                ?? SkyLightBridge.shared.productName(for: id)
                ?? (isBuiltin ? "內建螢幕" : "外接螢幕 \(id)")
            let key = keyFor(uuid: uuid, id: id)

            let record = DisplayRecord(
                displayID: id,
                uuid: uuid,
                name: name,
                isBuiltin: isBuiltin,
                isEnabled: isEnabled,
                isAsleep: isAsleep,
                appDisconnected: !isEnabled,
                lastSeen: now,
                mirroredOfID: isMirroredSlave ? mirrorTarget : nil
            )
            mergedByKey[key] = record
            orderedKeys.append(key)
        }

        // 保留先前被軟斷線、現在可能不再出現在 online list 的螢幕（memento），排除虛擬占位螢幕
        for old in saved where old.appDisconnected {
            let key = keyFor(uuid: old.uuid, id: old.displayID)
            if virtualKeys.contains(key) {
                continue
            }
            if mergedByKey[key] == nil {
                var memento = old
                memento.isEnabled = false
                memento.isAsleep = false
                mergedByKey[key] = memento
                orderedKeys.append(key)
            }
        }

        let result = orderedKeys.compactMap { mergedByKey[$0] }
            .sorted { a, b in
                if a.isBuiltin != b.isBuiltin { return a.isBuiltin && !b.isBuiltin }
                return a.displayID < b.displayID
            }

        if persist {
            saveRecords(result)
        }
        return result
    }

    func resolveDisplay(query: String?, in displays: [DisplayRecord]) throws -> DisplayRecord {
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            let lower = q.lowercased()
            if let id = CGDirectDisplayID(q), let match = displays.first(where: { $0.displayID == id }) {
                return match
            }
            if let match = displays.first(where: { ($0.uuid ?? "").lowercased() == lower }) {
                return match
            }
            if let match = displays.first(where: { ($0.uuid ?? "").lowercased().hasPrefix(lower) }) {
                return match
            }
            if let match = displays.first(where: { $0.name.lowercased() == lower }) {
                return match
            }
            if let match = displays.first(where: { $0.name.lowercased().contains(lower) }) {
                return match
            }
            throw DisplayToggleError.displayNotFound(q)
        }

        // 未指定目標時：如果剛好只有 1 個外接螢幕，就預設操作它
        let externals = displays.filter { !$0.isBuiltin }
        if externals.count == 1 {
            return externals[0]
        }
        if displays.count == 1 {
            return displays[0]
        }
        throw DisplayToggleError.ambiguousTarget
    }

    /// 透過 pmset displaysleepnow 讓顯示器立即進入休眠（關閉背光與訊號）。
    /// 在闔蓋且僅有 1 台外接螢幕時使用，可避免軟斷線導致 WindowServer 徹底移除 displayID 而無法以軟體開回（error 1001）。
    private func sleepDisplaysNow() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw DisplayToggleError.sleepCommandFailed(error.localizedDescription)
        }
        guard process.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DisplayToggleError.sleepCommandFailed(errText?.isEmpty == false ? errText! : "exit \(process.terminationStatus)")
        }
    }

    func setDisplayEnabled(_ target: DisplayRecord, enabled: Bool, force: Bool = false) throws {
        var displays = listDisplays(persist: false)
        var current = findMatchingDisplay(for: target, in: displays) ?? target

        let clamshellClosed = isClamshellClosed()
        let activeCount = displays.filter { $0.isEnabled }.count
        if !enabled && !force {
            if current.isBuiltin {
                throw DisplayToggleError.refusedBuiltinDisplay(current.name)
            }
            // 闔蓋且只剩最後一台實體外接螢幕時，改用顯示器休眠（pmset displaysleepnow），
            // 避免 CGSConfigureDisplayEnabled(..., false) 讓 WindowServer 徹底移除 displayID（之後 on 會 error 1001）。
            if clamshellClosed && activeCount <= 1 && current.isEnabled {
                try sleepDisplaysNow()
                Thread.sleep(forTimeInterval: 0.4)
                let refreshedDisplays = listDisplays(persist: true)
                _ = refreshedDisplays
                notifyStateChanged()
                return
            }
            if !clamshellClosed && activeCount <= 1 && current.isEnabled {
                throw DisplayToggleError.refusedLastActiveDisplay(current.name)
            }
        }

        let subsystemAsleep = isDisplaySubsystemAsleep()

        // 若目標狀態與現況一致，且不是「要開啟休眠中的螢幕」，直接略過（避免重複呼叫觸發 1001）
        if current.isEnabled == enabled && !(enabled && (current.isAsleep || subsystemAsleep)) {
            saveRecords(displays)
            notifyStateChanged()
            return
        }

        // WindowServer 在顯示休眠期間會暫緩熱插拔與組態交易，導致 CGCompleteDisplayConfiguration 逾時 (1014)。
        // 操作前先喚醒顯示子系統並等待狀態穩定。
        var wakeAssertion: IOPMAssertionID = 0
        defer {
            if wakeAssertion != 0 {
                IOPMAssertionRelease(wakeAssertion)
            }
        }

        if current.isAsleep || subsystemAsleep {
            wakeAssertion = wakeDisplaysAndWait(for: current, timeout: 3.5)
            displays = listDisplays(persist: false)
            if let refreshed = findMatchingDisplay(for: current, in: displays) {
                current = refreshed
            }
            // 若只是休眠，喚醒後螢幕已恢復啟用且不再休眠，就不需要再送 CGSConfigureDisplayEnabled
            if enabled && current.isEnabled && !current.isAsleep {
                saveRecords(displays)
                notifyStateChanged()
                return
            }
            if !enabled && !current.isEnabled {
                saveRecords(displays)
                notifyStateChanged()
                return
            }
        }

        // 在闔蓋模式下軟斷線後，外接螢幕會從 CGGetOnlineDisplayList 消失且舊 ID 失效；
        // 重新開啟前先觸發 SLSDetectDisplays 並以 UUID 重新解析最新的 live displayID。
        if enabled && liveDisplayID(for: current) == nil {
            if let redetectedID = redetectAndWait(for: current, timeout: 2.5) {
                displays = listDisplays(persist: false)
                if let refreshed = findMatchingDisplay(for: current, in: displays) {
                    current = refreshed
                } else {
                    current.displayID = redetectedID
                }
                if isOnlineDisplayAwakeAndEnabled(current.displayID) {
                    if let idx = displays.firstIndex(where: { recordsMatch($0, current) }) {
                        displays[idx].isEnabled = true
                        displays[idx].isAsleep = false
                        displays[idx].appDisconnected = false
                        displays[idx].lastSeen = Date().timeIntervalSince1970
                    } else {
                        current.isEnabled = true
                        current.isAsleep = false
                        current.appDisconnected = false
                        current.lastSeen = Date().timeIntervalSince1970
                        displays.append(current)
                    }
                    saveRecords(displays)
                    notifyStateChanged()
                    return
                }
            }
        }

        var liveMirrorTarget = CGDisplayMirrorsDisplay(current.displayID)
        var isCurrentlyMirrored = (liveMirrorTarget != kCGNullDirectDisplay)

        let maxAttempts = 3
        var lastError: Error?

        for attempt in 1...maxAttempts {
            if attempt > 1 {
                if isDisplaySubsystemAsleep() {
                    let retryAssertion = wakeDisplaysAndWait(for: current, timeout: 3.0)
                    if retryAssertion != 0 {
                        IOPMAssertionRelease(retryAssertion)
                    }
                }
                if enabled {
                    _ = redetectAndWait(for: current, timeout: 1.5)
                } else {
                    Thread.sleep(forTimeInterval: 0.5)
                }

                displays = listDisplays(persist: false)
                if let refreshed = findMatchingDisplay(for: current, in: displays) {
                    current = refreshed
                    if current.isEnabled == enabled && !(enabled && current.isAsleep) {
                        lastError = nil
                        break
                    }
                }
            }

            liveMirrorTarget = CGDisplayMirrorsDisplay(current.displayID)
            isCurrentlyMirrored = (liveMirrorTarget != kCGNullDirectDisplay)

            do {
                if enabled {
                    try SkyLightBridge.shared.setDisplayEnabled(
                        current.displayID,
                        enabled: true,
                        unmirrorFirst: false,
                        mirrorTarget: current.mirroredOfID
                    )
                } else {
                    try SkyLightBridge.shared.setDisplayEnabled(
                        current.displayID,
                        enabled: false,
                        unmirrorFirst: isCurrentlyMirrored,
                        mirrorTarget: nil
                    )
                }
                lastError = nil
                break
            } catch let err as DisplayToggleError {
                lastError = err
                let canRetryOfflineEnable = enabled && liveDisplayID(for: current) == nil
                guard err.isRetryableCGError || canRetryOfflineEnable else {
                    throw err
                }
            } catch {
                throw error
            }
        }

        if let err = lastError {
            if enabled,
               case DisplayToggleError.configurationFailed(_, let code) = err,
               code == 1001,
               liveDisplayID(for: current) == nil {
                throw DisplayToggleError.displayDroppedInClamshell(current.name)
            }
            throw err
        }

        // 更新 memento 狀態（保留斷線前的鏡像目標，開啟時可自動復原）
        let savedMirrorTarget = enabled ? current.mirroredOfID : (isCurrentlyMirrored ? liveMirrorTarget : nil)
        if let idx = displays.firstIndex(where: { recordsMatch($0, current) }) {
            displays[idx].isEnabled = enabled
            displays[idx].isAsleep = false
            displays[idx].appDisconnected = !enabled
            displays[idx].lastSeen = Date().timeIntervalSince1970
            displays[idx].mirroredOfID = savedMirrorTarget
        } else {
            var updated = current
            updated.isEnabled = enabled
            updated.isAsleep = false
            updated.appDisconnected = !enabled
            updated.lastSeen = Date().timeIntervalSince1970
            updated.mirroredOfID = savedMirrorTarget
            displays.append(updated)
        }
        saveRecords(displays)
        notifyStateChanged()
    }

    func reconnectAll() -> [String] {
        var wakeAssertion: IOPMAssertionID = 0
        if isDisplaySubsystemAsleep() {
            wakeAssertion = wakeDisplaysAndWait(for: nil, timeout: 3.5)
        }
        defer {
            if wakeAssertion != 0 {
                IOPMAssertionRelease(wakeAssertion)
            }
        }

        let displays = listDisplays(persist: true)
        var errors: [String] = []
        for display in displays where !display.isEnabled || display.isAsleep {
            do {
                try setDisplayEnabled(display, enabled: true, force: true)
            } catch {
                errors.append("\(display.name) (ID \(display.displayID)): \(error.localizedDescription)")
            }
        }
        return errors
    }
}
