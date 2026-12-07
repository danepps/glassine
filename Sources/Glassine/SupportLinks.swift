import Foundation

/// Where the Help menu sends people: the product page, and a new GitHub issue
/// that already says which Glassine and which macOS the report is about.
///
/// Glassine collects nothing and sends no crash reports, so a report someone
/// chooses to write is the only way a problem is ever heard about. The version
/// lines are put in for them because they are the first thing anyone would
/// have to ask for.
enum SupportLinks {

    static let website = URL(string: "https://www.danepps.com/glassine")!

    private static let newIssue = "https://github.com/danepps/glassine/issues/new"

    /// A new-issue page whose body starts with the version details. GitHub
    /// shows its sign-in page first to anyone who is not signed in, then
    /// carries on to the form with the body intact.
    static func reportProblem(appVersion: String, build: String, system: String) -> URL {
        var components = URLComponents(string: newIssue)!
        components.queryItems = [URLQueryItem(name: "body", value: issueBody(
            appVersion: appVersion, build: build, system: system))]
        return components.url!
    }

    static func issueBody(appVersion: String, build: String, system: String) -> String {
        """
        **What happened**


        **What I expected**


        **How to make it happen again**


        ---
        Glassine \(appVersion) (\(build))
        \(system)
        """
    }

    /// The running app's own report link.
    static var reportProblemForThisApp: URL {
        let info = Bundle.main.infoDictionary
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return reportProblem(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown version",
            build: info?["CFBundleVersion"] as? String ?? "unknown build",
            system: "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), "
                + architecture)
    }

    private static var architecture: String {
        #if arch(arm64)
        "Apple silicon"
        #else
        "Intel"
        #endif
    }
}
