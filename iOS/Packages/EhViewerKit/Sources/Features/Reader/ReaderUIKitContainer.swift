#if canImport(UIKit)
import Domain
import ReaderCore
import SwiftUI
import UIKit

struct ReaderUIKitContainer: UIViewControllerRepresentable {
    let snapshot: ReaderSessionSnapshot
    let displayMode: ReaderDisplayMode
    let direction: ReaderUIDirection
    let scaling: ReaderUIScaling
    let startPosition: ReaderUIStartPosition
    let jumpRequest: ReaderJumpRequest
    let configuration: ReaderConfiguration
    let controlsVisible: Bool
    let onRequestPage: (Int) -> Void
    let onRetryPage: (Int) -> Void
    let onCancelPage: (Int) -> Void
    let onVisiblePageChanged: (Int) -> Void
    let onToggleControls: () -> Void

    func makeUIViewController(context: Context) -> ReaderCollectionViewController {
        ReaderCollectionViewController(
            configuration: configuration,
            onRequestPage: onRequestPage,
            onRetryPage: onRetryPage,
            onCancelPage: onCancelPage,
            onVisiblePageChanged: onVisiblePageChanged,
            onToggleControls: onToggleControls
        )
    }

    func updateUIViewController(
        _ controller: ReaderCollectionViewController,
        context: Context
    ) {
        controller.apply(
            snapshot: snapshot,
            displayMode: displayMode,
            direction: direction,
            scaling: scaling,
            startPosition: startPosition,
            jumpRequest: jumpRequest,
            controlsVisible: controlsVisible
        )
    }
}

@MainActor
final class ReaderCollectionViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout {
    private let configuration: ReaderConfiguration
    private let onRequestPage: (Int) -> Void
    private let onRetryPage: (Int) -> Void
    private let onCancelPage: (Int) -> Void
    private let onVisiblePageChanged: (Int) -> Void
    private let onToggleControls: () -> Void

    private var collectionView: UICollectionView!
    private var snapshot: ReaderSessionSnapshot?
    private var displayMode = ReaderDisplayMode.paged
    private var direction = ReaderUIDirection.rightToLeft
    private var scaling = ReaderUIScaling.smart
    private var startPosition = ReaderUIStartPosition.topRight
    private var jumpRequest = ReaderJumpRequest(page: 0, revision: -1)
    private var imageSizes: [Int: CGSize] = [:]
    private var reportedPage = 0
    private var lastViewportSize = CGSize.zero
    private var previousIdleTimerState: Bool?
    private var previousBrightness: CGFloat?
    private var controlsVisible = true
    private var privacyShield: UIView?
    private var observesApplicationLifecycle = false

    init(
        configuration: ReaderConfiguration,
        onRequestPage: @escaping (Int) -> Void,
        onRetryPage: @escaping (Int) -> Void,
        onCancelPage: @escaping (Int) -> Void,
        onVisiblePageChanged: @escaping (Int) -> Void,
        onToggleControls: @escaping () -> Void
    ) {
        self.configuration = configuration
        self.onRequestPage = onRequestPage
        self.onRetryPage = onRetryPage
        self.onCancelPage = onCancelPage
        self.onVisiblePageChanged = onVisiblePageChanged
        self.onToggleControls = onToggleControls
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layout = makeLayout()
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .black
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = false
        collectionView.alwaysBounceVertical = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(
            ReaderPageCollectionCell.self,
            forCellWithReuseIdentifier: ReaderPageCollectionCell.reuseIdentifier
        )
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        applyCollectionBehavior()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        beginObservingApplicationLifecycle()
        applyActiveSystemControls()
        if UIApplication.shared.applicationState == .active {
            hidePrivacyShield()
        } else {
            showPrivacyShield()
        }
        requestConfiguredOrientation()
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        endObservingApplicationLifecycle()
        hidePrivacyShield()
        restoreActiveSystemControls()
        restoreOrientationPolicy()
    }

    override var prefersStatusBarHidden: Bool {
        configuration.fullscreen && !controlsVisible
    }

    override var prefersHomeIndicatorAutoHidden: Bool {
        configuration.fullscreen && !controlsVisible
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        switch configuration.rotation {
        case "portrait": .portrait
        case "landscape": .landscape
        case "free": .all
        default: UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let viewport = collectionView.bounds.size
        guard viewport.width > 0, viewport.height > 0, viewport != lastViewportSize else {
            return
        }
        lastViewportSize = viewport
        collectionView.collectionViewLayout.invalidateLayout()
        scrollToPage(reportedPage, animated: false)
        for case let cell as ReaderPageCollectionCell in collectionView.visibleCells {
            cell.viewportDidChange()
        }
    }

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: any UIViewControllerTransitionCoordinator
    ) {
        let retainedPage = currentCenteredPage() ?? reportedPage
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            self.lastViewportSize = .zero
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
            self.scrollToPage(retainedPage, animated: false)
            for case let cell as ReaderPageCollectionCell in self.collectionView.visibleCells {
                cell.viewportDidChange()
            }
        }
    }

    func apply(
        snapshot: ReaderSessionSnapshot,
        displayMode: ReaderDisplayMode,
        direction: ReaderUIDirection,
        scaling: ReaderUIScaling,
        startPosition: ReaderUIStartPosition,
        jumpRequest: ReaderJumpRequest,
        controlsVisible: Bool
    ) {
        loadViewIfNeeded()
        let countChanged = self.snapshot?.pageCount != snapshot.pageCount
        let layoutChanged = self.displayMode != displayMode || self.direction != direction
        let scalingChanged = self.scaling != scaling
        let startPositionChanged = self.startPosition != startPosition
        let controlsChanged = self.controlsVisible != controlsVisible
        self.snapshot = snapshot
        self.displayMode = displayMode
        self.direction = direction
        self.scaling = scaling
        self.startPosition = startPosition
        self.controlsVisible = controlsVisible

        if controlsChanged {
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
        }

        if layoutChanged {
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
            applyCollectionBehavior()
        }
        if countChanged {
            collectionView.reloadData()
        } else {
            configureVisibleCells()
        }
        if scalingChanged || startPositionChanged {
            for case let cell as ReaderPageCollectionCell in collectionView.visibleCells {
                cell.applyDisplayPreferences(scaling: scaling, startPosition: startPosition)
            }
        }
        if jumpRequest.revision != self.jumpRequest.revision || layoutChanged {
            self.jumpRequest = jumpRequest
            reportedPage = ReaderViewportPolicy.clampedPage(
                jumpRequest.page,
                pageCount: snapshot.pageCount
            )
            scrollToPage(reportedPage, animated: self.jumpRequest.revision >= 0 && !layoutChanged)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        snapshot?.pageCount ?? 0
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ReaderPageCollectionCell.reuseIdentifier,
            for: indexPath
        ) as? ReaderPageCollectionCell else {
            return UICollectionViewCell()
        }
        configure(cell, at: indexPath.item)
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        onRequestPage(indexPath.item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let viewport = collectionView.bounds.size
        if displayMode == .paged { return viewport }
        return ReaderViewportPolicy.continuousItemSize(
            imageSize: imageSizes[indexPath.item],
            viewport: viewport,
            direction: direction
        )
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        reportCenteredPage()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { reportCenteredPage() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        reportCenteredPage()
    }

    private func configureVisibleCells() {
        guard let snapshot else { return }
        for indexPath in collectionView.indexPathsForVisibleItems
            where snapshot.states.indices.contains(indexPath.item) {
            guard let cell = collectionView.cellForItem(at: indexPath) as? ReaderPageCollectionCell else {
                continue
            }
            configure(cell, at: indexPath.item)
        }
    }

    private func configure(_ cell: ReaderPageCollectionCell, at index: Int) {
        guard let snapshot, snapshot.states.indices.contains(index) else { return }
        cell.configure(
            page: index,
            state: snapshot.states[index],
            scaling: scaling,
            startPosition: startPosition,
            continuous: displayMode == .continuous,
            onRetry: { [weak self] in self?.onRetryPage(index) },
            onCancel: { [weak self] in self?.onCancelPage(index) },
            onImageSize: { [weak self] imageSize in
                guard let self, self.imageSizes[index] != imageSize else { return }
                self.imageSizes[index] = imageSize
                if self.displayMode == .continuous {
                    self.collectionView.collectionViewLayout.invalidateLayout()
                }
            },
            onToggleControls: onToggleControls
        )
    }

    private func makeLayout() -> UICollectionViewFlowLayout {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = direction.isVertical ? .vertical : .horizontal
        layout.minimumLineSpacing = ReaderLayoutPolicy.pageSpacing(displayMode: displayMode)
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        return layout
    }

    private func applyCollectionBehavior() {
        collectionView.isPagingEnabled = displayMode == .paged
        collectionView.decelerationRate = displayMode == .paged ? .fast : .normal
        collectionView.alwaysBounceVertical = direction.isVertical
        collectionView.alwaysBounceHorizontal = !direction.isVertical
        collectionView.semanticContentAttribute = direction == .rightToLeft
            ? .forceRightToLeft
            : .forceLeftToRight
    }

    private func scrollToPage(_ proposedPage: Int, animated: Bool) {
        guard let snapshot, snapshot.pageCount > 0,
              collectionView.bounds.width > 0, collectionView.bounds.height > 0 else { return }
        let page = ReaderViewportPolicy.clampedPage(proposedPage, pageCount: snapshot.pageCount)
        collectionView.layoutIfNeeded()
        collectionView.scrollToItem(
            at: IndexPath(item: page, section: 0),
            at: direction.isVertical ? .centeredVertically : .centeredHorizontally,
            animated: animated
        )
    }

    private func reportCenteredPage() {
        guard let page = currentCenteredPage(), page != reportedPage else { return }
        reportedPage = page
        onVisiblePageChanged(page)
    }

    private func currentCenteredPage() -> Int? {
        let visible = collectionView.indexPathsForVisibleItems
        guard !visible.isEmpty else { return nil }
        let center = CGPoint(
            x: collectionView.contentOffset.x + collectionView.bounds.midX,
            y: collectionView.contentOffset.y + collectionView.bounds.midY
        )
        if let exact = collectionView.indexPathForItem(at: center) { return exact.item }
        return visible.min { lhs, rhs in
            let left = collectionView.layoutAttributesForItem(at: lhs)?.center ?? .zero
            let right = collectionView.layoutAttributesForItem(at: rhs)?.center ?? .zero
            let leftDistance = hypot(left.x - center.x, left.y - center.y)
            let rightDistance = hypot(right.x - center.x, right.y - center.y)
            return leftDistance < rightDistance
        }?.item
    }

    private func requestConfiguredOrientation() {
        guard let windowScene = view.window?.windowScene else { return }
        let mask: UIInterfaceOrientationMask
        switch configuration.rotation {
        case "portrait": mask = .portrait
        case "landscape": mask = .landscape
        case "free": mask = .all
        default: return
        }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    private func restoreOrientationPolicy() {
        guard ["portrait", "landscape", "free"].contains(configuration.rotation),
              let windowScene = view.window?.windowScene else { return }
        let mask: UIInterfaceOrientationMask = UIDevice.current.userInterfaceIdiom == .pad
            ? .all
            : .allButUpsideDown
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    private func beginObservingApplicationLifecycle() {
        guard !observesApplicationLifecycle else { return }
        observesApplicationLifecycle = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    private func endObservingApplicationLifecycle() {
        guard observesApplicationLifecycle else { return }
        observesApplicationLifecycle = false
        NotificationCenter.default.removeObserver(
            self,
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.removeObserver(
            self,
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    private func applyActiveSystemControls() {
        if configuration.keepScreenOn, previousIdleTimerState == nil {
            previousIdleTimerState = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        if configuration.usesCustomBrightness, previousBrightness == nil {
            previousBrightness = view.window?.screen.brightness ?? UIScreen.main.brightness
            let brightness = CGFloat(configuration.brightness)
            (view.window?.screen ?? UIScreen.main).brightness = brightness
        }
    }

    private func restoreActiveSystemControls() {
        if let previousIdleTimerState {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerState
            self.previousIdleTimerState = nil
        }
        if let previousBrightness {
            (view.window?.screen ?? UIScreen.main).brightness = previousBrightness
            self.previousBrightness = nil
        }
    }

    @objc private func applicationWillResignActive() {
        // Install the cover at window level before iOS captures the app-switcher preview.
        showPrivacyShield()
        restoreActiveSystemControls()
    }

    @objc private func applicationDidBecomeActive() {
        hidePrivacyShield()
        applyActiveSystemControls()
    }

    private func showPrivacyShield() {
        guard privacyShield == nil, let window = view.window else { return }
        let shield = ReaderPrivacyShieldView(frame: window.bounds)
        shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(shield)
        privacyShield = shield
    }

    private func hidePrivacyShield() {
        privacyShield?.removeFromSuperview()
        privacyShield = nil
    }
}

@MainActor
private final class ReaderPrivacyShieldView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        accessibilityViewIsModal = true
        accessibilityLabel = "阅读内容已隐藏"

        let imageView = UIImageView(image: UIImage(systemName: "eye.slash.fill"))
        imageView.tintColor = .white
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34)
        let label = UILabel()
        label.text = "阅读内容已隐藏"
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .headline)
        let stack = UIStackView(arrangedSubviews: [imageView, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
private final class ReaderPageCollectionCell: UICollectionViewCell {
    static let reuseIdentifier = "ReaderPageCollectionCell"

    private let zoomView = ReaderZoomScrollView()
    private let statusStack = UIStackView()
    private let statusLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let activityIndicator = UIActivityIndicatorView(style: .large)
    private let actionButton = UIButton(type: .system)
    private var decodeTask: Task<Void, Never>?
    private var contentMarker: String?
    private var scaling = ReaderUIScaling.smart
    private var startPosition = ReaderUIStartPosition.topRight
    private var continuous = false
    private var action: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        contentView.backgroundColor = .black
        zoomView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(zoomView)

        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusStack.axis = .vertical
        statusStack.alignment = .center
        statusStack.spacing = 12
        statusStack.isLayoutMarginsRelativeArrangement = true
        statusStack.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 18,
            leading: 20,
            bottom: 18,
            trailing: 20
        )
        statusStack.backgroundColor = UIColor(white: 0.08, alpha: 0.78)
        statusStack.layer.cornerRadius = 14
        contentView.addSubview(statusStack)

        statusLabel.textColor = .white
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressView.progressTintColor = .white
        progressView.trackTintColor = UIColor.white.withAlphaComponent(0.22)
        progressView.widthAnchor.constraint(equalToConstant: 180).isActive = true
        activityIndicator.color = .white
        actionButton.tintColor = .white
        actionButton.addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)
        statusStack.addArrangedSubview(activityIndicator)
        statusStack.addArrangedSubview(progressView)
        statusStack.addArrangedSubview(statusLabel)
        statusStack.addArrangedSubview(actionButton)

        NSLayoutConstraint.activate([
            zoomView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            zoomView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            zoomView.topAnchor.constraint(equalTo: contentView.topAnchor),
            zoomView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            statusStack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            statusStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            statusStack.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.82)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        decodeTask?.cancel()
        decodeTask = nil
        contentMarker = nil
        action = nil
        zoomView.clearImage()
    }

    func configure(
        page: Int,
        state: ReaderPageState,
        scaling: ReaderUIScaling,
        startPosition: ReaderUIStartPosition,
        continuous: Bool,
        onRetry: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onImageSize: @escaping (CGSize) -> Void,
        onToggleControls: @escaping () -> Void
    ) {
        self.scaling = scaling
        self.startPosition = startPosition
        self.continuous = continuous
        zoomView.configure(
            scaling: scaling,
            startPosition: startPosition,
            continuous: continuous,
            onToggleControls: onToggleControls
        )
        accessibilityLabel = "第 \(page + 1) 页"

        switch state {
        case .idle:
            showStatus("等待载入第 \(page + 1) 页", activity: true)
        case let .loading(phase, progress):
            let title = switch phase {
            case .checkingCache: "正在检查缓存…"
            case .requestingToken: "正在获取页面 Token…"
            case .resolvingImage: "正在解析图片地址…"
            case .downloading: "正在下载第 \(page + 1) 页…"
            case .saving: "正在保存页面…"
            }
            showStatus(title, progress: progress, buttonTitle: "取消", action: onCancel)
        case let .ready(content):
            startDecode(content, onImageSize: onImageSize, onRetry: onRetry)
        case let .failed(error, attemptCount):
            let presentation = ErrorPresenter.presentation(for: error)
            showStatus(
                "\(presentation.title)\n第 \(page + 1) 页载入失败（第 \(attemptCount) 次）",
                buttonTitle: "重试",
                action: onRetry
            )
        case .cancelled:
            showStatus("第 \(page + 1) 页已取消", buttonTitle: "重新载入", action: onRetry)
        }
    }

    func applyDisplayPreferences(
        scaling: ReaderUIScaling,
        startPosition: ReaderUIStartPosition
    ) {
        self.scaling = scaling
        self.startPosition = startPosition
        zoomView.configure(
            scaling: scaling,
            startPosition: startPosition,
            continuous: continuous
        )
    }

    func viewportDidChange() {
        zoomView.viewportDidChange()
    }

    private func startDecode(
        _ content: ReaderPageContent,
        onImageSize: @escaping (CGSize) -> Void,
        onRetry: @escaping () -> Void
    ) {
        let marker = "\(content.data.count):\(content.fileExtension ?? "")"
        if contentMarker == marker, zoomView.hasImage {
            hideStatus()
            return
        }
        contentMarker = marker
        decodeTask?.cancel()
        showStatus("正在使用 ImageIO 解码…", activity: true)
        let data = content.data
        let screenScale = window?.screen.scale ?? UIScreen.main.scale
        let viewport = bounds.size == .zero ? UIScreen.main.bounds.size : bounds.size
        let maximumPixelDimension = scaling == .original
            ? nil
            : Int(max(viewport.width, viewport.height) * screenScale * 3)

        decodeTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> Result<DecodedReaderPage, ReaderImageDecodingError> in
                do {
                    let metadata = try ReaderImageDecoder.metadata(for: data)
                    let image = try ReaderImageDecoder.decode(
                        data,
                        maximumPixelDimension: maximumPixelDimension
                    )
                    return .success(DecodedReaderPage(image: image, metadata: metadata))
                } catch let error as ReaderImageDecodingError {
                    return .failure(error)
                } catch {
                    return .failure(.decodeFailed)
                }
            }.value
            guard !Task.isCancelled, let self, self.contentMarker == marker else { return }
            switch result {
            case let .success(decoded):
                let image = UIImage(cgImage: decoded.image, scale: screenScale, orientation: .up)
                let pixelSize = CGSize(
                    width: decoded.metadata.pixelWidth,
                    height: decoded.metadata.pixelHeight
                )
                self.zoomView.setImage(image, pixelSize: pixelSize)
                self.hideStatus()
                onImageSize(pixelSize)
            case .failure:
                self.showStatus(
                    "图片解码失败",
                    buttonTitle: "重新下载",
                    action: onRetry
                )
            }
        }
    }

    private func showStatus(
        _ title: String,
        activity: Bool = false,
        progress: ReaderDownloadProgress? = nil,
        buttonTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        statusStack.isHidden = false
        statusLabel.text = title
        self.action = action
        if activity {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
        }
        activityIndicator.isHidden = !activity
        if let fraction = progress?.fractionCompleted {
            progressView.isHidden = false
            progressView.progress = Float(fraction)
        } else {
            progressView.isHidden = true
        }
        if let buttonTitle {
            actionButton.isHidden = false
            actionButton.setTitle(buttonTitle, for: .normal)
        } else {
            actionButton.isHidden = true
            actionButton.setTitle(nil, for: .normal)
        }
    }

    private func hideStatus() {
        statusStack.isHidden = true
        activityIndicator.stopAnimating()
        action = nil
    }
}

private struct DecodedReaderPage: @unchecked Sendable {
    // CGImage is immutable after creation. The wrapper only crosses from the decode task to the
    // main actor and never exposes mutable Core Graphics state.
    let image: CGImage
    let metadata: ReaderImageMetadata
}

@MainActor
private final class ReaderZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var imagePixelSize = CGSize.zero
    private var scaling = ReaderUIScaling.smart
    private var startPosition = ReaderUIStartPosition.topRight
    private var continuous = false
    private var onToggleControls: (() -> Void)?
    private var lastViewportSize = CGSize.zero
    private var isApplyingLayout = false

    var hasImage: Bool { imageView.image != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .black
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        decelerationRate = .fast
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(didDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(didSingleTap))
        singleTap.require(toFail: doubleTap)
        singleTap.cancelsTouchesInView = false
        addGestureRecognizer(singleTap)
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastViewportSize else {
            alignImageInViewport()
            return
        }
        viewportDidChange()
    }

    func configure(
        scaling: ReaderUIScaling,
        startPosition: ReaderUIStartPosition,
        continuous: Bool,
        onToggleControls: (() -> Void)? = nil
    ) {
        let changed = self.scaling != scaling
            || self.startPosition != startPosition
            || self.continuous != continuous
        self.scaling = scaling
        self.startPosition = startPosition
        self.continuous = continuous
        if let onToggleControls { self.onToggleControls = onToggleControls }
        if changed { applyImageLayout(preservingZoom: false) }
    }

    func setImage(_ image: UIImage, pixelSize: CGSize) {
        imageView.image = image
        imagePixelSize = pixelSize
        applyImageLayout(preservingZoom: false)
    }

    func clearImage() {
        imageView.image = nil
        imagePixelSize = .zero
        imageView.frame = .zero
        contentSize = .zero
        contentInset = .zero
        minimumZoomScale = 1
        maximumZoomScale = 1
        zoomScale = 1
    }

    func viewportDidChange() {
        lastViewportSize = bounds.size
        applyImageLayout(preservingZoom: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        alignImageInViewport()
        updatePanAvailability()
    }

    @objc private func didSingleTap() {
        onToggleControls?()
    }

    @objc private func didDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let target = min(maximumZoomScale, minimumZoomScale * 2.5)
        let point = recognizer.location(in: imageView)
        let width = bounds.width / target
        let height = bounds.height / target
        zoom(to: CGRect(
            x: point.x - width / 2,
            y: point.y - height / 2,
            width: width,
            height: height
        ), animated: true)
    }

    private func applyImageLayout(preservingZoom: Bool) {
        guard !isApplyingLayout, let image = imageView.image,
              bounds.width > 0, bounds.height > 0 else { return }
        isApplyingLayout = true
        defer { isApplyingLayout = false }
        let previousMultiplier = preservingZoom
            ? max(1, zoomScale / max(minimumZoomScale, 0.0001))
            : 1
        setZoomScale(1, animated: false)
        minimumZoomScale = 1
        maximumZoomScale = 4
        let logicalImageSize = imagePixelSize == .zero ? image.size : imagePixelSize
        let size = ReaderViewportPolicy.displaySize(
            imageSize: logicalImageSize,
            viewport: bounds.size,
            scaling: scaling
        )
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        setZoomScale(min(maximumZoomScale, previousMultiplier), animated: false)
        alignImageInViewport()
        if !preservingZoom { applyInitialContentOffset() }
        updatePanAvailability()
    }

    private func alignImageInViewport() {
        let horizontalSpace = max(0, bounds.width - contentSize.width)
        let verticalSpace = max(0, bounds.height - contentSize.height)
        let left = horizontalSpace * startPosition.horizontalAlignment
        let top = verticalSpace * startPosition.verticalAlignment
        contentInset = UIEdgeInsets(
            top: top,
            left: left,
            bottom: verticalSpace - top,
            right: horizontalSpace - left
        )
    }

    private func applyInitialContentOffset() {
        let horizontalRange = max(0, contentSize.width - bounds.width)
        let verticalRange = max(0, contentSize.height - bounds.height)
        setContentOffset(
            CGPoint(
                x: horizontalRange * startPosition.horizontalAlignment,
                y: verticalRange * startPosition.verticalAlignment
            ),
            animated: false
        )
    }

    private func updatePanAvailability() {
        // The outer collection owns a normal page/continuous swipe while the image fits the
        // viewport. Oversized paged content and explicitly zoomed content remain pannable.
        let isZoomed = zoomScale > minimumZoomScale + 0.01
        let isOversized = contentSize.width > bounds.width + 1
            || contentSize.height > bounds.height + 1
        panGestureRecognizer.isEnabled = isZoomed || (!continuous && isOversized)
    }
}

#else
import ReaderCore
import SwiftUI

struct ReaderUIKitContainer: View {
    let snapshot: ReaderSessionSnapshot
    let displayMode: ReaderDisplayMode
    let direction: ReaderUIDirection
    let scaling: ReaderUIScaling
    let startPosition: ReaderUIStartPosition
    let jumpRequest: ReaderJumpRequest
    let configuration: ReaderConfiguration
    let controlsVisible: Bool
    let onRequestPage: (Int) -> Void
    let onRetryPage: (Int) -> Void
    let onCancelPage: (Int) -> Void
    let onVisiblePageChanged: (Int) -> Void
    let onToggleControls: () -> Void

    var body: some View {
        ContentUnavailableView(
            "阅读器仅支持 iOS 与 iPadOS",
            systemImage: "iphone"
        )
    }
}
#endif
