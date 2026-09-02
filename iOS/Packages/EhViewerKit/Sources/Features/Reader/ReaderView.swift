import Domain
import Foundation
import ReaderCore
import SwiftUI

public struct ReaderView: View {
    private let gallery: Gallery
    private let pipeline: ReaderPipeline?
    private let providedSession: ReaderSession?
    private let libraryRepository: (any LibraryRepository)?
    private let configuration: ReaderConfiguration
    private let initialPage: Int?

    @State private var session: ReaderSession?
    @State private var error: AppError?

    public init(
        gallery: Gallery,
        pipeline: ReaderPipeline,
        libraryRepository: any LibraryRepository,
        configuration: ReaderConfiguration,
        initialPage: Int? = nil
    ) {
        self.gallery = gallery
        self.pipeline = pipeline
        providedSession = nil
        self.libraryRepository = libraryRepository
        self.configuration = configuration
        self.initialPage = initialPage
    }

    public init(
        gallery: Gallery,
        session: ReaderSession,
        configuration: ReaderConfiguration,
        initialPage: Int? = nil
    ) {
        self.gallery = gallery
        pipeline = nil
        providedSession = session
        libraryRepository = nil
        self.configuration = configuration
        self.initialPage = initialPage
    }

    public var body: some View {
        Group {
            if let session {
                ReaderSessionScreen(
                    session: session,
                    gallery: gallery,
                    libraryRepository: libraryRepository,
                    configuration: configuration,
                    initialPage: initialPage
                )
            } else if let error {
                ErrorPlaceholderView(error: error) {
                    self.error = nil
                    Task { await createSession() }
                }
            } else {
                ProgressView("正在准备阅读器…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(gallery.title ?? "阅读器")
        .task {
            await createSession()
        }
    }

    private func createSession() async {
        guard session == nil, error == nil else { return }
        if let providedSession {
            session = providedSession
            return
        }
        do {
            guard let pipeline else { throw AppError.file(.notReadable) }
            session = try await pipeline.makeSession(for: gallery)
        } catch let appError as AppError {
            self.error = appError
        } catch {
            self.error = .network(.badResponse)
        }
    }
}

private struct ReaderSessionScreen: View {
    @StateObject private var model: ReaderViewModel
    @StateObject private var systemStatus = ReaderSystemStatusModel()
    @State private var displayMode = ReaderDisplayMode.paged
    @State private var direction: ReaderUIDirection
    @State private var sliderPage = 0
    @State private var controlsVisible: Bool

    private let configuration: ReaderConfiguration

    init(
        session: ReaderSession,
        gallery: Gallery,
        libraryRepository: (any LibraryRepository)?,
        configuration: ReaderConfiguration,
        initialPage: Int?
    ) {
        self.configuration = configuration
        let progressSink: (@Sendable (Int) async -> Void)?
        if let repository = libraryRepository {
            progressSink = { @Sendable page in
                let timestamp = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
                try? await repository.upsertBookmark(BookmarkRecord(
                    gallery: gallery,
                    page: page,
                    time: timestamp
                ))
            }
        } else {
            progressSink = nil
        }
        _model = StateObject(wrappedValue: ReaderViewModel(
            session: session,
            configuration: configuration,
            initialPage: initialPage,
            progressSink: progressSink
        ))
        _direction = State(initialValue: ReaderUIDirection(
            configurationValue: configuration.direction
        ))
        _controlsVisible = State(initialValue: !configuration.fullscreen)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let snapshot = model.snapshot {
                ReaderUIKitContainer(
                    snapshot: snapshot,
                    displayMode: ReaderLayoutPolicy.displayMode(
                        requested: displayMode,
                        direction: direction
                    ),
                    direction: direction,
                    scaling: ReaderUIScaling(configurationValue: configuration.scaling),
                    startPosition: ReaderUIStartPosition(
                        configurationValue: configuration.startPosition
                    ),
                    jumpRequest: model.jumpRequest,
                    configuration: configuration,
                    controlsVisible: controlsVisible,
                    onRequestPage: model.requestPage,
                    onRetryPage: model.retryPage,
                    onCancelPage: model.cancelPage,
                    onVisiblePageChanged: model.visiblePageChanged,
                    onToggleControls: toggleControls
                )
                .privacySensitive()
            } else if let error = model.error {
                ErrorPlaceholderView(error: error)
                    .background(Color.black)
            } else {
                ProgressView("正在载入页面…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }

            if let snapshot = model.snapshot,
               configuration.showsClock || configuration.showsBattery || configuration.showsProgress {
                readerHUD(snapshot: snapshot)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controlsVisible, let snapshot = model.snapshot, snapshot.pageCount > 0 {
                jumpBar(pageCount: snapshot.pageCount)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Menu {
                    if direction.isVertical {
                        Label("纵向连续分页", systemImage: ReaderDisplayMode.continuous.systemImage)
                    } else {
                        Picker("列表模式", selection: $displayMode) {
                            ForEach(ReaderDisplayMode.allCases, id: \.self) { mode in
                                Label(mode.title, systemImage: mode.systemImage).tag(mode)
                            }
                        }
                    }
                    Picker("阅读方向", selection: $direction) {
                        ForEach(ReaderUIDirection.allCases, id: \.self) { value in
                            Text(value.title).tag(value)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("阅读布局")
            }
        }
        .readerSystemChrome(
            controlsVisible: controlsVisible,
            fullscreen: configuration.fullscreen
        )
        .onChange(of: model.visiblePage, initial: true) { _, page in
            sliderPage = page
        }
        .task {
            systemStatus.start(monitorsBattery: configuration.showsBattery)
            await model.start()
        }
        .onDisappear {
            systemStatus.stop()
            Task { await model.stop() }
        }
    }

    private func readerHUD(snapshot: ReaderSessionSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 12) {
                if configuration.showsClock {
                    Label {
                        Text(context.date, style: .time)
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "clock")
                    }
                    .accessibilityLabel("时间 \(context.date.formatted(date: .omitted, time: .shortened))")
                }

                if configuration.showsBattery {
                    Label(
                        systemStatus.percentage.map { "\($0)%" } ?? "--%",
                        systemImage: systemStatus.systemImage
                    )
                    .monospacedDigit()
                    .accessibilityLabel(systemStatus.percentage.map { "电量 \($0)%" } ?? "电量未知")
                }

                if configuration.showsProgress {
                    Label(
                        ReaderHUDFormatter.pageText(
                            page: model.visiblePage,
                            pageCount: snapshot.pageCount
                        ),
                        systemImage: "book.pages"
                    )
                    .monospacedDigit()
                    .accessibilityLabel(
                        "第 \(model.visiblePage + 1) 页，共 \(snapshot.pageCount) 页"
                    )
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.black.opacity(0.68), in: Capsule())
            .padding(.top, 8)
        }
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.18)) {
            controlsVisible.toggle()
        }
    }

    private func jumpBar(pageCount: Int) -> some View {
        HStack(spacing: 12) {
            Button {
                model.jump(to: sliderPage - 1)
            } label: {
                Image(systemName: "chevron.backward")
            }
            .disabled(sliderPage <= 0)
            .accessibilityLabel("上一页")

            Slider(
                value: Binding(
                    get: { Double(sliderPage) },
                    set: { sliderPage = Int($0.rounded()) }
                ),
                in: 0...Double(max(0, pageCount - 1)),
                step: 1,
                onEditingChanged: { editing in
                    if !editing { model.jump(to: sliderPage) }
                }
            )
            .accessibilityLabel("快速跳页")
            .accessibilityValue("第 \(sliderPage + 1) 页")

            Text("\(sliderPage + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 34, alignment: .trailing)

            Button {
                model.jump(to: sliderPage + 1)
            } label: {
                Image(systemName: "chevron.forward")
            }
            .disabled(sliderPage >= pageCount - 1)
            .accessibilityLabel("下一页")
        }
        .tint(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.82))
    }
}

private extension View {
    @ViewBuilder
    func readerSystemChrome(controlsVisible: Bool, fullscreen: Bool) -> some View {
        #if os(iOS)
        toolbar(controlsVisible ? .visible : .hidden, for: .navigationBar)
            .statusBarHidden(fullscreen && !controlsVisible)
            .persistentSystemOverlays(fullscreen && !controlsVisible ? .hidden : .automatic)
        #else
        self
        #endif
    }
}
