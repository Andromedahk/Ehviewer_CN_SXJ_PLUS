import Domain
import Foundation
import SwiftUI

public struct AboutView: View {
    @Environment(\.locale) private var locale

    private let appInfo: AppVersionInfo
    private let versionChecker: any VersionChecking
    @State private var versionResult: VersionCheckResult?
    @State private var isChecking = false
    @State private var checkFailed = false

    public init(appInfo: AppVersionInfo, versionChecker: any VersionChecking) {
        self.appInfo = appInfo
        self.versionChecker = versionChecker
    }

    public var body: some View {
        Form {
            Section {
                Text(AppLocalization.string(.aboutDeclaration, locale: locale))
                    .font(.callout)
                Text(AppLocalization.format(
                    .aboutVersion,
                    locale: locale,
                    appInfo.version,
                    appInfo.build
                ))
                Text(AppLocalization.format(
                    .aboutDistribution,
                    locale: locale,
                    appInfo.distribution.title
                ))
                    .foregroundStyle(.secondary)
            }

            Section {
                Link(destination: appInfo.projectURL) {
                    Label {
                        AppText(.aboutProject)
                    } icon: {
                        Image(systemName: "link")
                    }
                }
                Link(destination: appInfo.releasesURL) {
                    Label {
                        AppText(.aboutReleases)
                    } icon: {
                        Image(systemName: "shippingbox")
                    }
                }
                Link(destination: appInfo.issuesURL) {
                    Label {
                        AppText(.aboutIssues)
                    } icon: {
                        Image(systemName: "exclamationmark.bubble")
                    }
                }
                NavigationLink {
                    LicensesView()
                } label: {
                    Label {
                        AppText(.aboutLicenses)
                    } icon: {
                        Image(systemName: "doc.text")
                    }
                }
            }

            Section {
                Button {
                    checkForUpdates()
                } label: {
                    if isChecking {
                        ProgressView()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Label {
                            AppText(.aboutCheckUpdates)
                        } icon: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                }
                .disabled(isChecking)

                if let versionResult {
                    versionStatus(versionResult)
                } else if checkFailed {
                    Label {
                        AppText(.aboutUpdateFailed)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(AppLocalization.string(.settingsAbout, locale: locale))
    }

    @ViewBuilder
    private func versionStatus(_ result: VersionCheckResult) -> some View {
        switch result.state {
        case .upToDate:
            Label {
                Text(AppLocalization.format(
                    .aboutUpToDate,
                    locale: locale,
                    result.latestVersion ?? appInfo.version
                ))
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            .foregroundStyle(.green)
        case .updateAvailable:
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(AppLocalization.format(
                        .aboutUpdateAvailable,
                        locale: locale,
                        result.latestVersion ?? ""
                    ))
                } icon: {
                    Image(systemName: "arrow.up.circle")
                }
                if let releaseURL = result.releaseURL {
                    Link(destination: releaseURL) {
                        AppText(.aboutReleases)
                    }
                }
            }
            .foregroundStyle(.orange)
        case .managedByTestFlight:
            Label {
                AppText(.aboutManagedByTestFlight)
            } icon: {
                Image(systemName: "testtube.2")
            }
            .foregroundStyle(.secondary)
        }
    }

    private func checkForUpdates() {
        isChecking = true
        checkFailed = false
        Task {
            defer { isChecking = false }
            do {
                versionResult = try await versionChecker.check()
            } catch {
                checkFailed = true
            }
        }
    }
}

private struct LicenseEntry: Identifiable {
    let id: String
    let name: String
    let license: String
    let sourceURL: URL
}

public struct LicensesView: View {
    @Environment(\.locale) private var locale

    private let application: [LicenseEntry] = [
        LicenseEntry(
            id: "ehviewer",
            name: "EhViewer",
            license: "GPL-3.0",
            sourceURL: URL(string: "https://github.com/Andromedahk/Ehviewer_CN_SXJ_PLUS/blob/main/LICENSE")!
        )
    ]
    private let dependencies: [LicenseEntry] = [
        LicenseEntry(
            id: "amsmb2",
            name: "AMSMB2 / libsmb2",
            license: "LGPL-2.1",
            sourceURL: URL(string: "https://github.com/amosavian/AMSMB2")!
        ),
        LicenseEntry(
            id: "swcompression",
            name: "SWCompression",
            license: "MIT",
            sourceURL: URL(string: "https://github.com/tsolomko/SWCompression")!
        ),
        LicenseEntry(
            id: "bitbytedata",
            name: "BitByteData",
            license: "MIT",
            sourceURL: URL(string: "https://github.com/tsolomko/BitByteData")!
        ),
        LicenseEntry(
            id: "libarchive-swift",
            name: "libarchive-swift",
            license: "BSD-2-Clause",
            sourceURL: URL(string: "https://github.com/everpcpc/libarchive-swift")!
        )
    ]

    public init() {}

    public var body: some View {
        List {
            Section {
                ForEach(application) { entry in
                    LicenseRow(entry: entry)
                }
            } header: {
                AppText(.licensesApplication)
            }

            Section {
                ForEach(dependencies) { entry in
                    LicenseRow(entry: entry)
                }
            } header: {
                AppText(.licensesDependencies)
            } footer: {
                Text(AppLocalization.string(.licensesOfflineDescription, locale: locale))
            }
        }
        .navigationTitle(AppLocalization.string(.licensesTitle, locale: locale))
    }
}

private struct LicenseRow: View {
    let entry: LicenseEntry

    var body: some View {
        Link(destination: entry.sourceURL) {
            HStack {
                Text(entry.name)
                Spacer()
                Text(entry.license)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
