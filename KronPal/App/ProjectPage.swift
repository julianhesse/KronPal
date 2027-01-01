import SwiftUI

/// KronPal's pages on GitHub.
nonisolated enum ProjectPage {
  static let home = URL(string: "https://github.com/julianhesse/KronPal")!
  static let releases = home.appending(path: "releases")
  /// A new issue that only says which versions are in use. The user sees it before sending.
  static func newIssue(app: String, system: OperatingSystemVersion) -> URL {
    let macOS = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    return home.appending(path: "issues/new").appending(
      queryItems: [URLQueryItem(name: "body", value: "\n\nKronPal \(app)\nmacOS \(macOS)")])
  }
}

#if os(macOS)
  /// Both only open a page in the browser, so KronPal itself never needs the network.
  struct ProjectPageCommands: Commands {
    var body: some Commands {
      CommandGroup(after: .appInfo) {
        Button("Check for Updates…") { NSWorkspace.shared.open(ProjectPage.releases) }
      }
      // Instead of "KronPal Help", as there is no help book to open.
      CommandGroup(replacing: .help) {
        Button("Report a Problem…") {
          let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
          let system = ProcessInfo.processInfo.operatingSystemVersion
          NSWorkspace.shared.open(ProjectPage.newIssue(app: app, system: system))
        }
      }
    }
  }
#endif
