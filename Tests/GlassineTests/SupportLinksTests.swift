import Foundation
import Testing
@testable import Glassine

extension MacAppTests {
    @Suite("Help menu links")
    struct SupportLinksTests {
        @Test("The report link opens a new issue that already names the versions")
        func reportLinkCarriesVersions() throws {
            let url = SupportLinks.reportProblem(
                appVersion: "1.13.1", build: "32", system: "macOS 27.2.0, Apple silicon")
            #expect(url.host == "github.com")
            #expect(url.path == "/danepps/glassine/issues/new")
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let body = try #require(components.queryItems?.first { $0.name == "body" }?.value)
            #expect(body.contains("Glassine 1.13.1 (32)"))
            #expect(body.contains("macOS 27.2.0, Apple silicon"))
            #expect(body.hasPrefix("**What happened**"))
        }

        @Test("Characters that would end the query early are escaped")
        func bodyIsEscaped() {
            let url = SupportLinks.reportProblem(
                appVersion: "1.0 & more", build: "#7", system: "macOS 27.2.0")
            let raw = url.absoluteString
            #expect(!raw.contains(" "))
            #expect(!raw.contains("#7"))
            #expect(!raw.contains("& more"))
        }

        @Test("The running app can build its own report link")
        func liveLink() {
            #expect(SupportLinks.reportProblemForThisApp.absoluteString
                .hasPrefix("https://github.com/danepps/glassine/issues/new?body="))
        }
    }
}
