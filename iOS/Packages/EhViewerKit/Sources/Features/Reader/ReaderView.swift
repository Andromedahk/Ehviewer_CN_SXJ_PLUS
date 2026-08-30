import Domain
import Foundation
import ReaderCore
import SwiftUI

public struct ReaderView: View {
    private let gallery: Gallery
    private let pipeline: ReaderPipeline
    private let libraryRepository: any LibraryRepository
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
        self.libraryRepository = libraryRepository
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
        do {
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
    @State private var displayMode = ReaderDisplayMode.paged
    @State private var direction: ReaderUIDirection
    @State private var sliderPage = 0

    private let configuration: ReaderConfiguration

    init(
        session: ReaderSession,
        gallery: Gallery,
        libraryRepository: any LibraryRepository,
        configuration: ReaderConfiguration,
        initialPage: Int?
    ) {
        self.configuration = configuration
        _model = StateObject(wrappedValue: ReaderViewModel(
            session: session,
            configuration: configuration,
            initialPage: initialPage,
            progressSink: { page in
                let timestamp = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
                try? await libraryRepository.upsertBookmark(BookmarkRecord(
                    gallery: gallery,
                    page: page,
                    time: timestamp
                ))
            }
        ))
        _direction = State(initialValue: ReaderUIDirection(
            configurationValue: configuration.direction
        ))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let snapshot = model.snapshot {
                ReaderUIKitContainer(
                    snapshot: snapshot,
                    displayMode: displayMode,
                    direction: direction,
                    scaling: ReaderUIScaling(configurationValue: configuration.scaling),
                    jumpRequest: model.jumpRequest,
                    configuration: configuration,
                    onRequestPage: model.requestPage,
                    onRetryPage: model.retryPage,
                    onCancelPage: model.cancelPage,
                    onVisiblePageChanged: model.visiblePageChanged
                )
            } else if let error = model.error {
                ErrorPlaceholderView(error: error)
                    .background(Color.black)
            } else {
                ProgressView("正在载入页面…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }

            if configuration.showsProgress, let snapshot = model.snapshot {
                Text("\(model.visiblePage + 1) / \(snapshot.pageCount)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(.top, 8)
                    .accessibilityLabel("第 \(model.visiblePage + 1) 页，共 \(snapshot.pageCount) 页")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let snapshot = model.snapshot, snapshot.pageCount > 0 {
                jumpBar(pageCount: snapshot.pageCount)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Menu {
                    Picker("列表模式", selection: $displayMode) {
                        ForEach(ReaderDisplayMode.allCases, id: \.self) { mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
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
        .onChange(of: model.visiblePage, initial: true) { _, page in
            sliderPage = page
        }
        .task {
            await model.start()
        }
        .onDisappear {
            Task { await model.stop() }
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
