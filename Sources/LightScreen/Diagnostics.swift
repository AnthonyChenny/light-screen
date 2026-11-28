import AppKit
import ApplicationServices

enum Diagnostics {
    static func run(arguments: [String]) -> Int32? {
        switch arguments.first {
        case "--diagnose":
            _ = NSApplication.shared
            let system = NativeSystem()
            let screens = system.displays()
            var reported: [String: Any] = [
                "accessibilityGranted": system.trusted,
                "bundleIdentifier": Bundle.main.bundleIdentifier ?? "command-line",
                "displayName": appDisplayName,
                "displayCount": screens.count,
                "displays": screens.map { screen -> [String: Any] in
                    [
                        "name": screen.name, "builtIn": screen.isBuiltin,
                        "widthPoints": screen.frame.width, "heightPoints": screen.frame.height,
                        "visibleWidthPoints": screen.visible.width, "visibleHeightPoints": screen.visible.height,
                    ]
                },
            ]
            if system.trusted {
                reported["manageableWindowCount"] = system.windows().count
            } else {
                reported["manageableWindowCount"] = NSNull()
            }
            return emit(reported, status: 0)

        case "--smoke-window":
            guard arguments.count == 3, let pid = pid_t(arguments[1]), pid > 0,
                let nonce = UUID(uuidString: arguments[2])
            else {
                return emit(["passed": false, "reason": "请使用 scripts/window-smoke.sh 创建专用测试窗口"], status: 2)
            }
            _ = NSApplication.shared
            return smokeTest(pid: pid, nonce: nonce)
        case "--help":
            print(
                "LightScreen --diagnose    输出本次启动身份的只读 JSON 诊断。\nscripts/window-smoke.sh    从系统启动应用，验证专用测试窗口在各屏幕上的归位。")
            return 0
        default:
            return nil
        }
    }

    private static func smokeTest(pid: pid_t, nonce: UUID) -> Int32 {
        let expected = "local.lightscreen.smoke.\(nonce.uuidString.lowercased())"
        let system = NativeSystem(testProcess: pid)
        guard system.trusted else { return emit(["passed": false, "reason": "「\(appDisplayName)」当前未获窗口控制权限"], status: 3) }
        guard let fixture = NSRunningApplication(processIdentifier: pid), !fixture.isTerminated,
            fixture.bundleIdentifier == expected, fixture.executableURL?.lastPathComponent == "WindowFixture",
            fixture.activationPolicy == .accessory
        else {
            return emit(["passed": false, "reason": "未找到本次验证创建的专用测试进程"], status: 2)
        }

        let deadline = Date().addingTimeInterval(4)
        var target: LiveWindow?
        repeat {
            let candidates = system.windows().filter { $0.app == expected }
            if candidates.count == 1 {
                target = candidates[0]
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline && !fixture.isTerminated
        guard let target else { return emit(["passed": false, "reason": "无法唯一识别专用测试窗口"], status: 4) }
        let screens = system.displays()
        var checks: [[String: Any]] = []
        for screen in screens {
            guard !fixture.isTerminated, owns(target.id, pid: pid) else {
                return emit(["passed": false, "reason": "测试进程退出或窗口归属改变"], status: 4)
            }
            let area = screen.visible.insetBy(dx: 18, dy: 18)
            let desired = CGRect(
                x: area.minX, y: area.minY,
                width: min(643, area.width), height: min(403, area.height))
            let actual = system.move(target.id, to: desired)
            // Read the independent desktop snapshot after the server has had a turn to publish the new frame.
            var published: CGRect?
            let until = Date().addingTimeInterval(0.8)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                published = system.windows().first(where: { $0.app == expected && $0.id == target.id })?.frame
                if equal(published, desired) { break }
            } while Date() < until
            checks.append(["display": screen.name, "matched": equal(actual, desired) && equal(published, desired)])
        }
        let passed = !checks.isEmpty && checks.allSatisfy { ($0["matched"] as? Bool) == true }
        return emit(["passed": passed, "checkedDisplayCount": screens.count, "checks": checks], status: passed ? 0 : 1)
    }

    private static func owns(_ id: CGWindowID, pid: pid_t) -> Bool {
        guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
            let owner = info.first?[kCGWindowOwnerPID as String] as? NSNumber
        else { return false }
        return owner.int32Value == pid
    }

    private static func equal(_ actual: CGRect?, _ target: CGRect) -> Bool {
        guard let actual else { return false }
        return abs(actual.minX - target.minX) <= 1.5 && abs(actual.minY - target.minY) <= 1.5
            && abs(actual.width - target.width) <= 1.5 && abs(actual.height - target.height) <= 1.5
    }

    private static func emit(_ object: [String: Any], status: Int32) -> Int32 {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]),
            let string = String(data: data, encoding: .utf8)
        {
            print(string)
        }
        return status
    }
}
