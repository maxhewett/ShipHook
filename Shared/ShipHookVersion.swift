import AppKit

enum ShipHookVersion {
    static func displayBuild(_ build: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmm"
        guard build.count == 10, let date = formatter.date(from: build), formatter.string(from: date) == build else {
            return build
        }
        formatter.dateFormat = "ddMMyyHHmm"
        return formatter.string(from: date)
    }

    @MainActor static func showAboutPanel() {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        NSApp.orderFrontStandardAboutPanel(options: build.map { [.version: displayBuild($0)] } ?? [:])
    }
}
