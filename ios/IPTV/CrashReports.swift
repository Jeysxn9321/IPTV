import Foundation
import MetricKit
import UIKit

/// iOS's own crash and hang reports, kept on the device and shared only when the person asks. Nothing is sent by
/// itself and nothing else is collected.
final class CrashReports: NSObject, MXMetricManagerSubscriber {
    private static let shared = CrashReports()
    private static let kept = 10

    /// At launch.
    static func start() { MXMetricManager.shared.add(shared) }

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Reports")
    }

    /// The reports, oldest first (their names are dates).
    static var files: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads where !(payload.crashDiagnostics ?? []).isEmpty || !(payload.hangDiagnostics ?? []).isEmpty {
            Self.save(payload.jsonRepresentation(), date: payload.timeStampEnd)
        }
    }

    private static func save(_ data: Data, date: Date) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        var url = folder.appendingPathComponent(name + ".json")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name)-\(n).json")
            n += 1
        }
        // an error's own text could quote an address, and addresses hold private keys: taken out before it is kept
        let clean = scrub(String(decoding: data, as: UTF8.self))
        // iOS may hand a report over while the device is locked
        try? Data(clean.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        for old in files.dropLast(kept) { try? FileManager.default.removeItem(at: old) }
    }

    /// Anything shaped like an address becomes "[address]" (JSON may write its slashes as "\/").
    static func scrub(_ text: String) -> String {
        text.replacingOccurrences(of: #"[A-Za-z][A-Za-z0-9+.\-]*:(\\?/){2}[^"\s]*"#, with: "[address]", options: .regularExpression)
    }

    /// The header and each report in one text.
    static func combined() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        var text = """
        \(info["CFBundleDisplayName"] as? String ?? "IPTV") \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))
        iOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        \(model)

        """
        let reports = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        if reports.isEmpty { text += "\n" + String(localized: "No crash was recorded.") + "\n" }
        for report in reports { text += "\n" + report + "\n" }
        return text
    }

    /// The system's share sheet with the text file; on an iPad it points at `source` (or the middle of the screen).
    @MainActor
    static func share(from: UIViewController, source: UIView?) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("IPTV-report.txt")
        guard (try? Data(combined().utf8).write(to: file, options: .atomic)) != nil else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        let anchor: UIView = source ?? from.view
        sheet.popoverPresentationController?.sourceView = anchor
        if source == nil {
            sheet.popoverPresentationController?.sourceRect = CGRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 0, height: 0)
            sheet.popoverPresentationController?.permittedArrowDirections = []
        } else {
            sheet.popoverPresentationController?.sourceRect = anchor.bounds
        }
        from.present(sheet, animated: true)
    }
}
