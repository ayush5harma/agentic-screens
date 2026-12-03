import AgenticScreensCore
import AppKit

/// Safari through AppleScript (osascript, so the calling terminal's
/// Automation grant applies, exactly as with agent-screen). Only the exact
/// window id recorded at creation is ever moved or closed: a window's name is
/// its tab's title, and closing by name once closed the owner's window.
struct ScriptError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

enum Safari {
    static let bundleID = "com.apple.Safari"

    static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
    }

    static var isRunning: Bool { pid != nil }

    /// `count of windows`, or the error text (-1743 means Automation denied).
    static func automationProbe() -> Result<Int, ScriptError> {
        let r = osa("tell application \"Safari\" to return count of windows")
        if r.ok, let n = Int(r.stdout) { return .success(n) }
        return .failure(ScriptError(message: r.stderr.isEmpty ? r.stdout : r.stderr))
    }

    /// `is running` first: a bare `tell` would launch Safari. A closed window
    /// can outlive its close as an invisible tab-less object, so a window
    /// counts as alive only while it holds a tab. nil when Safari did not
    /// answer: unknown is never taken for gone (tearing down under a live
    /// window would drop it onto the owner's display).
    static func windowAlive(_ id: Int) -> Bool? {
        let r = osa("""
        on run argv
          if application "Safari" is not running then return false
          tell application "Safari"
            set w to (item 1 of argv) as integer
            if not (exists window id w) then return false
            return ((count tabs of window id w) > 0)
          end tell
        end run
        """, [String(id)], timeout: 15)
        switch (r.ok, r.stdout) {
        case (true, "true"): return true
        case (true, "false"): return false
        default: return nil
        }
    }

    /// Open `url` in a new window and move it onto `bounds` in the same
    /// script, so it spends as little time as possible wherever Safari first
    /// puts it. Only a window that is new AND shows `url` is taken (Safari
    /// reports the URL as given, an empty path becoming "/"); if the owner
    /// opened a window at the same moment and the two cannot be told apart,
    /// nothing is moved and `up` fails. Returns the window id or the error.
    static func openWindow(url: String, bounds: CGRect) -> Result<Int, ScriptError> {
        let r = osa("""
        on run argv
          set u to item 1 of argv
          set b to {(item 2 of argv) as integer, (item 3 of argv) as integer, (item 4 of argv) as integer, (item 5 of argv) as integer}
          tell application "Safari"
            set oldIds to id of every window
            make new document with properties {URL:u}
            repeat 50 times
              set matches to {}
              set others to 0
              set allIds to id of every window
              repeat with x in allIds
                set wid to contents of x
                if oldIds does not contain wid then
                  set tu to ""
                  try
                    set tu to URL of current tab of window id wid
                  end try
                  if tu is u or tu is (u & "/") then
                    set end of matches to wid
                  else if tu is not "" then
                    set others to others + 1
                  end if
                end if
              end repeat
              if (count matches) = 1 then
                set wid to item 1 of matches
                try
                  set bounds of window id wid to b
                end try
                return wid
              else if (count matches) > 1 then
                error "Safari has " & (count matches) & " new windows showing that URL; none was moved"
              end if
              delay 0.1
            end repeat
            error "no new Safari window shows that URL (" & others & " other new window(s)); none was moved"
          end tell
        end run
        """, [url] + rect(bounds))
        if r.ok, let id = Int(r.stdout) { return .success(id) }
        return .failure(ScriptError(message: r.stderr.isEmpty ? r.stdout : r.stderr))
    }

    static func bounds(_ id: Int) -> CGRect? {
        let r = osa("""
        on run argv
          tell application "Safari" to return bounds of window id ((item 1 of argv) as integer)
        end run
        """, [String(id)])
        let n = r.stdout.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard r.ok, n.count == 4 else { return nil }
        return CGRect(x: n[0], y: n[1], width: n[2] - n[0], height: n[3] - n[1])
    }

    @discardableResult
    static func setBounds(_ id: Int, _ b: CGRect) -> Bool {
        osa("""
        on run argv
          tell application "Safari" to set bounds of window id ((item 1 of argv) as integer) to {(item 2 of argv) as integer, (item 3 of argv) as integer, (item 4 of argv) as integer, (item 5 of argv) as integer}
        end run
        """, [String(id)] + rect(b)).ok
    }

    static func close(_ id: Int) {
        osa("""
        on run argv
          tell application "Safari" to close window id ((item 1 of argv) as integer)
        end run
        """, [String(id)])
    }

    /// `set index` is ignored while Safari is in the background, so it is
    /// sent again once Safari is active (agent-screen's trap (b)).
    static func raiseAndActivate(_ id: Int) -> Bool {
        osa("""
        on run argv
          set w to (item 1 of argv) as integer
          tell application "Safari"
            set index of window id w to 1
            activate
            set index of window id w to 1
          end tell
        end run
        """, [String(id)]).ok
    }

    @discardableResult
    static func activate(bundleID: String) -> Bool {
        osa("""
        on run argv
          tell application id (item 1 of argv) to activate
        end run
        """, [bundleID]).ok
    }

    /// The page's answer to `js`, or nil when Safari refuses (JavaScript from
    /// Apple Events off) or the window is gone.
    static func doJavaScript(_ id: Int, _ js: String) -> String? {
        let r = osa("""
        on run argv
          tell application "Safari" to return do JavaScript (item 2 of argv) in current tab of window id ((item 1 of argv) as integer)
        end run
        """, [String(id), js])
        return r.ok ? r.stdout : nil
    }

    static func tabTitle(_ id: Int) -> String? {
        let r = osa("""
        on run argv
          tell application "Safari" to return name of current tab of window id ((item 1 of argv) as integer)
        end run
        """, [String(id)])
        return r.ok ? r.stdout : nil
    }

    /// The bundle id of the frontmost app, asked fresh each time in a new
    /// process (a long-running process's NSWorkspace answer goes stale
    /// without a run loop), the way agent-screen asks.
    static func frontApp() -> String? {
        let r = runProcess("/usr/bin/osascript", ["-l", "JavaScript", "-e",
                    "ObjC.import('AppKit'); $.NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier.js"], timeout: 10)
        return r.ok && !r.stdout.isEmpty ? r.stdout : nil
    }

    static let loginWindow = "com.apple.loginwindow"

    /// The frontmost app, waiting out the moment after a display appears or
    /// goes when loginwindow reads as frontmost (measured on macOS 27.3).
    /// A locked screen still answers loginwindow after `wait` seconds.
    static func stableFrontApp(wait: Double = 3) -> String? {
        let deadline = Date().addingTimeInterval(wait)
        var front = frontApp()
        while front == loginWindow && Date() < deadline {
            usleep(200_000)
            front = frontApp()
        }
        return front
    }

    /// The message travels as argv: spliced into the source, a quote in it
    /// would end the string and the rest would run as AppleScript.
    static func notify(_ message: String, subtitle: String) -> Bool {
        osa("""
        on run argv
          display notification (item 1 of argv) with title "Agent needs you" subtitle (item 2 of argv)
        end run
        """, [message, subtitle]).ok
    }

    private static func rect(_ b: CGRect) -> [String] {
        [b.minX, b.minY, b.maxX, b.maxY].map { String(Int($0.rounded())) }
    }
}

/// The optional claude-for-safari bridge's local hub (127.0.0.1:29170 by
/// default): its tab list, for the bridge's own id of the agent window's tab.
enum Hub {
    struct Tab {
        let windowID: String
        let tabID: String
        let url: String
    }

    /// The lookup is off when AGENTIC_SCREENS_HUB=off.
    static var enabled: Bool { HubPolicy.endpoint(setting: Env.all["AGENTIC_SCREENS_HUB"]) != nil }

    /// 15 s, as agent-screen measured: the list fans out to every extension
    /// copy. An empty list is a real answer.
    static func query(timeout: Double = 15) -> (reply: HubReply, tabs: [Tab]) {
        guard let base = HubPolicy.endpoint(setting: Env.all["AGENTIC_SCREENS_HUB"]),
              let url = URL(string: base + "/call") else { return (.refused, []) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"tool":"tabs","args":{}}"#.utf8)
        let sem = DispatchSemaphore(value: 0)
        var tabs: [Tab]?
        var refused = false
        URLSession.shared.dataTask(with: req) { data, _, error in
            defer { sem.signal() }
            if (error as? URLError)?.code == .cannotConnectToHost { refused = true }
            guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["result"] as? [[String: Any]] else { return }
            tabs = list.map { t in
                Tab(windowID: string(t["windowId"]), tabID: string(t["tabId"]), url: t["url"] as? String ?? "")
            }
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 1)
        if let tabs { return (.answered, tabs) }
        return (refused ? .refused : .noAnswer, [])
    }

    /// The tab in the one window the bridge did not list before; told apart
    /// by url if two windows are new; no id rather than a wrong one.
    static func findTab(before: Set<String>, url: String, timeout: Double) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let (reply, tabs) = query()
            var new = tabs.filter { !before.contains($0.windowID) }
            if Set(new.map(\.windowID)).count > 1 { new = new.filter { $0.url == url } }
            let found = !new.isEmpty && Set(new.map(\.windowID)).count == 1
            if found { return new[0].tabID }
            if HubPolicy.step(reply, tabListed: false) == .giveUp { return nil }
            usleep(250_000)
        } while Date() < deadline
        return nil
    }

    private static func string(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }
}
