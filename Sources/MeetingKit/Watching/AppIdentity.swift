import AppKit
import Darwin

/// Finds the app a user would recognise behind an audio process.
enum AppIdentity {
    /// Web pages in Safari, and in apps built on it, record from this shared helper.
    static let webKitHelper = "com.apple.WebKit.GPU"

    static func app(pid: pid_t, bundleID: String) -> MicApp? {
        if bundleID == webKitHelper {
            let safari = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
            return MicApp(name: safari.isEmpty ? "A web page" : "Safari", bundleID: bundleID, pid: pid)
        }
        guard let path = executablePath(pid: pid) else { return nil }
        // FaceTime leaves its audio to a macOS service.
        if (path as NSString).lastPathComponent == "avconferenced" {
            return MicApp(name: "FaceTime", bundleID: "com.apple.FaceTime", pid: pid)
        }
        // Chrome, Teams, Slack and others record from helpers inside the app the user opened.
        guard let appURL = outermostApp(of: path) else { return nil }
        let bundle = Bundle(url: appURL)
        let id = bundle?.bundleIdentifier ?? bundleID
        guard !id.isEmpty else { return nil }
        let name = bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? appURL.deletingPathExtension().lastPathComponent
        return MicApp(name: name, bundleID: id, pid: pid)
    }

    static func outermostApp(of path: String) -> URL? {
        let parts = (path as NSString).pathComponents
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[0...index])), isDirectory: true)
    }

    static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }
}
