import Domain
import Foundation
import SwiftUI

public struct DiagnosticsView: View {
    @Environment(\.locale) private var locale

    @ObservedObject private var settings: AppSettingsStore
    private let diagnostics: any DiagnosticLogManaging
    private let cacheMaintenance: any CacheMaintenanceManaging
    private let appInfo: AppVersionInfo
    @State private var snapshot = DiagnosticSnapshot(logs: [], parseFailures: [])
    @State private var cacheUsage = CacheUsage(
        networkMemoryBytes: 0,
        networkDiskBytes: 0,
        readerDiskBytes: 0
    )
    @State private var exportURL: URL?
    @State private var notice: AppLocalizationKey?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var showingClearConfirmation = false

    public init(
        settings: AppSettingsStore,
        diagnostics: any DiagnosticLogManaging,
        cacheMaintenance: any CacheMaintenanceManaging,
        appInfo: AppVersionInfo
    ) {
        _settings = ObservedObject(wrappedValue: settings)
        self.diagnostics = diagnostics
        self.cacheMaintenance = cacheMaintenance
        self.appInfo = appInfo
    }

    public var body: some View {
        Form {
            Section {
                Toggle(
                    AppLocalization.string(.diagnosticsSaveParseErrors, locale: locale),
                    isOn: saveParseErrorsBinding
                )
                Text(AppLocalization.string(.diagnosticsSaveParseErrorsDescription, locale: locale))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                LabeledContent(
                    AppLocalization.string(.diagnosticsLogs, locale: locale),
                    value: AppLocalization.format(
                        .diagnosticsLogCount,
                        locale: locale,
                        snapshot.logs.count
                    )
                )
                LabeledContent(
                    AppLocalization.string(.diagnosticsParseErrors, locale: locale),
                    value: AppLocalization.format(
                        .diagnosticsParseFailureCount,
                        locale: locale,
                        snapshot.parseFailures.count
                    )
                )

                Button {
                    exportDiagnostics()
                } label: {
                    Label {
                        AppText(.diagnosticsExport)
                    } icon: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .disabled(isWorking)

                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label {
                            AppText(.diagnosticsExportAgain)
                        } icon: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            } header: {
                AppText(.diagnosticsTitle)
            }

            Section {
                LabeledContent(
                    AppLocalization.string(.diagnosticsCache, locale: locale),
                    value: AppLocalization.format(
                        .diagnosticsCacheUsage,
                        locale: locale,
                        megabytes(cacheUsage.networkMemoryBytes + cacheUsage.networkDiskBytes),
                        megabytes(cacheUsage.readerDiskBytes)
                    )
                )
                Button(role: .destructive) {
                    clearCache()
                } label: {
                    Label {
                        AppText(.diagnosticsClearCache)
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .disabled(isWorking)
            } header: {
                AppText(.diagnosticsCache)
            }

            Section {
                if snapshot.parseFailures.isEmpty {
                    Text(AppLocalization.string(.diagnosticsNoData, locale: locale))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.parseFailures.suffix(5), id: \.id) { failure in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(failure.operation)
                                .font(.headline)
                            Text(failure.errorDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(failure.timestamp, style: .relative)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Button(role: .destructive) {
                    showingClearConfirmation = true
                } label: {
                    Label {
                        AppText(.diagnosticsClear)
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .disabled(isWorking || (snapshot.logs.isEmpty && snapshot.parseFailures.isEmpty))
            } header: {
                AppText(.diagnosticsParseErrors)
            }
        }
        .navigationTitle(AppLocalization.string(.diagnosticsTitle, locale: locale))
        .task {
            await refresh()
        }
        .alert(
            AppLocalization.string(notice ?? .diagnosticsTitle, locale: locale),
            isPresented: noticeBinding
        ) {
            Button(AppLocalization.string(.actionOK, locale: locale), role: .cancel) {
                notice = nil
                errorMessage = nil
            }
        } message: {
            Text(
                errorMessage
                    ?? AppLocalization.string(notice ?? .diagnosticsTitle, locale: locale)
            )
        }
        .confirmationDialog(
            AppLocalization.string(.diagnosticsClearConfirm, locale: locale),
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(AppLocalization.string(.diagnosticsClear, locale: locale), role: .destructive) {
                clearDiagnostics()
            }
            Button(AppLocalization.string(.actionCancel, locale: locale), role: .cancel) {}
        }
    }

    private var saveParseErrorsBinding: Binding<Bool> {
        Binding(
            get: { settings.diagnosticsSaveParseErrorResponses },
            set: { enabled in
                settings.setDiagnosticsSaveParseErrorResponses(enabled)
                Task {
                    await diagnostics.setSaveParseErrorBodies(enabled)
                }
            }
        )
    }

    private var noticeBinding: Binding<Bool> {
        Binding(
            get: { notice != nil || errorMessage != nil },
            set: { visible in
                if !visible {
                    notice = nil
                    errorMessage = nil
                }
            }
        )
    }

    private func refresh() async {
        snapshot = await diagnostics.snapshot()
        cacheUsage = await cacheMaintenance.usage()
    }

    private func exportDiagnostics() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                exportURL = try await diagnostics.export(application: appInfo)
                notice = .diagnosticsExported
                await refresh()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func clearDiagnostics() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await diagnostics.clear()
                notice = .diagnosticsCleared
                await refresh()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func clearCache() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                _ = try await cacheMaintenance.clear()
                notice = .diagnosticsCacheCleared
                await refresh()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func megabytes(_ bytes: Int) -> Double {
        Double(bytes) / 1_048_576
    }
}
