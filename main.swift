import AppKit
import Foundation

func printUsage() {
    let text = """
    DisplayToggle — macOS 螢幕軟斷線 / 重新連接小工具

    用法:
      DisplayToggle                    啟動選單列 (top bar) GUI 模式
      displaytoggle list               列出所有偵測到與先前軟斷線記住的螢幕
      displaytoggle on <目標|all>      開啟（重新連接）指定螢幕或全部螢幕
      displaytoggle off [目標]         關閉（軟斷線）指定螢幕
      displaytoggle toggle [目標]      切換指定螢幕開/關
      displaytoggle status [目標]      輸出螢幕目前狀態 (on / off)
      displaytoggle detect             重新偵測螢幕 (SLSDetectDisplays)
      displaytoggle --help             顯示這份說明

    參數:
      <目標>    可輸入 displayID、螢幕名稱（支援部分比對）或 UUID 前綴
                若省略且剛好只有 1 台外接螢幕，會自動選擇該外接螢幕
      --force   允許關閉內建螢幕或最後一個啟用中的螢幕
    """
    print(text)
}

func runCLI(args: [String]) -> Int32 {
    var force = false
    var positional: [String] = []
    for arg in args {
        if arg == "--force" || arg == "-f" {
            force = true
        } else if arg == "--help" || arg == "-h" || arg == "help" {
            printUsage()
            return 0
        } else {
            positional.append(arg)
        }
    }

    guard let command = positional.first?.lowercased() else {
        printUsage()
        return 0
    }
    let targetQuery = positional.count > 1 ? positional.dropFirst().joined(separator: " ") : nil

    do {
        switch command {
        case "list", "ls":
            let displays = DisplayManager.shared.listDisplays(persist: true)
            if displays.isEmpty {
                print("找不到任何螢幕。")
                return 0
            }
            for d in displays {
                let kind = d.isBuiltin ? "內建" : "外接"
                let state: String
                if !d.isEnabled {
                    state = "OFF"
                } else if d.isAsleep {
                    state = "SLP"
                } else {
                    state = "ON "
                }
                let sleepNote = d.isAsleep ? " [休眠中]" : ""
                let mirror = d.mirroredOfID.map { " [鏡像→\($0)]" } ?? ""
                let shortUUID = d.uuid.map { String($0.prefix(8)) } ?? "--------"
                print("[\(state)] ID=\(d.displayID)\t(\(kind))\tUUID=\(shortUUID)\t\(d.name)\(sleepNote)\(mirror)")
            }
            return 0

        case "detect":
            SkyLightBridge.shared.triggerRedetect()
            print("已觸發 SLSDetectDisplays() 重新偵測螢幕。")
            return 0

        case "status":
            let displays = DisplayManager.shared.listDisplays(persist: true)
            let target = try DisplayManager.shared.resolveDisplay(query: targetQuery, in: displays)
            print(target.isEnabled ? "on" : "off")
            return 0

        case "on", "enable", "connect":
            if targetQuery?.lowercased() == "all" {
                let errors = DisplayManager.shared.reconnectAll()
                if errors.isEmpty {
                    print("已嘗試開啟所有已斷線的螢幕。")
                    return 0
                } else {
                    for err in errors { fputs("錯誤: \(err)\n", stderr) }
                    return 1
                }
            }
            let displays = DisplayManager.shared.listDisplays(persist: false)
            let target = try DisplayManager.shared.resolveDisplay(query: targetQuery, in: displays)
            try DisplayManager.shared.setDisplayEnabled(target, enabled: true, force: true)
            print("已開啟: \(target.name) (ID \(target.displayID))")
            return 0

        case "off", "disable", "disconnect":
            let displays = DisplayManager.shared.listDisplays(persist: false)
            let target = try DisplayManager.shared.resolveDisplay(query: targetQuery, in: displays)
            try DisplayManager.shared.setDisplayEnabled(target, enabled: false, force: force)
            print("已關閉（軟斷線）: \(target.name) (ID \(target.displayID))")
            return 0

        case "toggle":
            let displays = DisplayManager.shared.listDisplays(persist: false)
            let target = try DisplayManager.shared.resolveDisplay(query: targetQuery, in: displays)
            let nextState = !target.isEnabled || target.isAsleep
            try DisplayManager.shared.setDisplayEnabled(target, enabled: nextState, force: force)
            print("\(nextState ? "已開啟" : "已關閉（軟斷線）"): \(target.name) (ID \(target.displayID))")
            return 0

        default:
            fputs("未知指令: \(command)\n\n", stderr)
            printUsage()
            return 1
        }
    } catch {
        fputs("錯誤: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
if !rawArgs.isEmpty {
    exit(runCLI(args: rawArgs))
}

let app = NSApplication.shared
let delegate = MenuBarController()
app.delegate = delegate
app.run()
