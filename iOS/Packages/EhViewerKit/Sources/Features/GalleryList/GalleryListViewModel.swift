import Domain
import Foundation
import SwiftUI

public enum GalleryPaginationStyle: Equatable, Sendable {
    case none
    case numbered(current: Int, total: Int)
    case cursor(resultCount: String?)
}

@MainActor
public final class GalleryListViewModel: ObservableObject {
    @Published public private(set) var query: GalleryListQuery
    @Published public private(set) var galleries: [Gallery] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var isLoadingMore = false
    @Published public private(set) var error: AppError?
    @Published public private(set) var paginationError: AppError?
    @Published public private(set) var hasNoWatchedTags = false
    @Published public private(set) var hasReachedPaginationEnd = false
    @Published public private(set) var paginationRequestID: String?

    private let repository: any GalleryListRepository
    private let imageSearchRequest: GalleryImageSearchRequest?
    private var pageResult: GalleryListResult?
    private var currentPage = 0
    private var hasLoaded = false
    private var generation = 0
    private var failedOperation: FailedOperation?

    private enum FailedOperation {
        case reload
        case next
        case replace(GalleryListPage)
    }

    public init(
        query: GalleryListQuery,
        repository: any GalleryListRepository,
        restoredSnapshot: GalleryListSnapshot? = nil,
        imageSearchRequest: GalleryImageSearchRequest? = nil
    ) {
        let restored = restoredSnapshot.flatMap { $0.query == query ? $0 : nil }
        self.query = restored?.query ?? query
        self.repository = repository
        self.imageSearchRequest = imageSearchRequest
        if let restored {
            galleries = Self.unique(restored.galleries)
            pageResult = restored.pageResult
            currentPage = restored.currentPage
            hasNoWatchedTags = restored.pageResult?.hasNoWatchedTags ?? false
            hasLoaded = true
            paginationRequestID = Self.requestID(
                for: restored.pageResult,
                currentPage: restored.currentPage
            )
        }
    }

    public var snapshot: GalleryListSnapshot {
        var paginationMetadata = pageResult
        paginationMetadata?.galleries = []
        return GalleryListSnapshot(
            query: query,
            galleries: galleries,
            pageResult: paginationMetadata,
            currentPage: currentPage
        )
    }

    public var allowsRefresh: Bool {
        query.source != .imageSearch || imageSearchRequest != nil
    }

    public var state: GalleryListState {
        if galleries.isEmpty {
            if isLoading { return .loading }
            if let error { return .failed(error) }
            return hasLoaded ? .empty : .loading
        }
        return .content(galleries)
    }

    public var canLoadMore: Bool {
        guard !isLoading, !isLoadingMore, !hasReachedPaginationEnd, let pageResult else {
            return false
        }
        if pageResult.pages < 0 {
            return pageResult.nextHref?.isEmpty == false
        }
        return pageResult.pages > currentPage + 1
    }

    public var paginationStyle: GalleryPaginationStyle {
        guard let pageResult else { return .none }
        if pageResult.pages < 0, pageResult.nextHref?.isEmpty == false {
            return .cursor(resultCount: pageResult.resultCount)
        }
        if pageResult.pages > 1 {
            return .numbered(current: currentPage + 1, total: pageResult.pages)
        }
        return .none
    }

    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await reload(forceRefresh: false)
    }

    public func refresh() async {
        await reload(forceRefresh: true)
    }

    public func retry() async {
        switch failedOperation {
        case .reload:
            await reload(forceRefresh: true)
        case .next:
            await loadNext()
        case let .replace(page):
            await replacePage(with: page)
        case nil:
            if galleries.isEmpty {
                await reload(forceRefresh: true)
            } else {
                await loadNext()
            }
        }
    }

    public func loadNext() async {
        guard canLoadMore, let pageResult else { return }
        let target: GalleryListPage
        if let href = pageResult.nextHref, !href.isEmpty {
            target = .cursor(href)
        } else {
            let next = pageResult.nextPage > currentPage
                ? pageResult.nextPage
                : currentPage + 1
            target = .number(next)
        }

        isLoadingMore = true
        paginationError = nil
        let requestGeneration = generation
        let previousGalleryCount = galleries.count
        do {
            let result = try await repository.fetchGalleries(
                query: query,
                page: target,
                forceRefresh: false
            )
            guard requestGeneration == generation else { return }
            appendUnique(result.galleries)
            if case let .number(index) = target {
                currentPage = index
            } else {
                currentPage += 1
            }
            consume(result)
            let appendedGalleryCount = galleries.count - previousGalleryCount
            hasReachedPaginationEnd = appendedGalleryCount == 0
                || !Self.resultHasMore(result, currentPage: currentPage)
            failedOperation = nil
        } catch {
            guard requestGeneration == generation else { return }
            let mapped = Self.map(error)
            if mapped != .cancelled {
                paginationError = mapped
                failedOperation = .next
            }
        }
        if requestGeneration == generation {
            isLoadingMore = false
            if paginationError == nil {
                paginationRequestID = hasReachedPaginationEnd
                    ? nil
                    : Self.requestID(for: pageResult, currentPage: currentPage)
            }
        }
    }

    public func applyCategories(_ categories: Set<GalleryCategory>) async {
        guard query.source.supportsCategoryFilter else { return }
        let mask = categories.reduce(into: 0) { $0 |= $1.rawValue }
        guard mask != query.includedCategoryMask else { return }
        query.includedCategoryMask = mask
        await reload(forceRefresh: true)
    }

    public func jump(toPage oneBasedPage: Int) async {
        guard case let .numbered(_, total) = paginationStyle,
              oneBasedPage > 0, oneBasedPage <= total else { return }
        await replacePage(with: .number(oneBasedPage - 1))
    }

    public func jump(to target: GalleryDateJump) async {
        guard case .cursor = paginationStyle,
              let cursor = pageResult?.nextHref, !cursor.isEmpty else { return }
        await replacePage(with: .dateJump(baseCursor: cursor, target: target))
    }

    private func reload(forceRefresh: Bool) async {
        generation += 1
        let requestGeneration = generation
        isLoading = true
        isLoadingMore = false
        error = nil
        paginationError = nil
        hasReachedPaginationEnd = false
        paginationRequestID = nil
        failedOperation = nil
        do {
            let result: GalleryListResult
            if query.source == .imageSearch {
                guard let imageSearchRequest else {
                    throw AppError.unsupported(.backgroundExecution)
                }
                result = try await repository.searchGalleriesByImage(imageSearchRequest)
            } else {
                result = try await repository.fetchGalleries(
                    query: query,
                    page: .initial,
                    forceRefresh: forceRefresh
                )
            }
            guard requestGeneration == generation else { return }
            galleries = Self.unique(result.galleries)
            currentPage = 0
            consume(result)
            hasLoaded = true
        } catch {
            guard requestGeneration == generation else { return }
            let mapped = Self.map(error)
            if mapped != .cancelled {
                if galleries.isEmpty {
                    self.error = mapped
                } else {
                    paginationError = mapped
                }
                failedOperation = .reload
            }
            hasLoaded = true
        }
        if requestGeneration == generation {
            isLoading = false
            paginationRequestID = Self.requestID(for: pageResult, currentPage: currentPage)
        }
    }

    private func replacePage(with page: GalleryListPage) async {
        generation += 1
        let requestGeneration = generation
        isLoading = true
        isLoadingMore = false
        error = nil
        paginationError = nil
        hasReachedPaginationEnd = false
        paginationRequestID = nil
        failedOperation = nil
        do {
            let result = try await repository.fetchGalleries(
                query: query,
                page: page,
                forceRefresh: true
            )
            guard requestGeneration == generation else { return }
            galleries = Self.unique(result.galleries)
            if case let .number(index) = page {
                currentPage = index
            } else {
                currentPage = 0
            }
            consume(result)
            hasLoaded = true
        } catch {
            guard requestGeneration == generation else { return }
            let mapped = Self.map(error)
            if mapped != .cancelled {
                if galleries.isEmpty {
                    self.error = mapped
                } else {
                    paginationError = mapped
                }
                failedOperation = .replace(page)
            }
        }
        if requestGeneration == generation {
            isLoading = false
            paginationRequestID = Self.requestID(for: pageResult, currentPage: currentPage)
        }
    }

    private func consume(_ result: GalleryListResult) {
        pageResult = result
        hasNoWatchedTags = result.hasNoWatchedTags
        if let customError = result.customError, !customError.isEmpty {
            paginationError = .remoteProtocolChanged
        }
    }

    private func appendUnique(_ newGalleries: [Gallery]) {
        var known = Set(galleries.map(\.gid))
        galleries.append(contentsOf: newGalleries.filter { known.insert($0.gid).inserted })
    }

    private static func unique(_ values: [Gallery]) -> [Gallery] {
        var known = Set<Int64>()
        return values.filter { known.insert($0.gid).inserted }
    }

    private static func resultHasMore(_ result: GalleryListResult, currentPage: Int) -> Bool {
        if result.pages < 0 {
            return result.nextHref?.isEmpty == false
        }
        return result.pages > currentPage + 1
    }

    private static func requestID(
        for result: GalleryListResult?,
        currentPage: Int
    ) -> String? {
        guard let result else { return nil }
        if result.pages < 0 {
            guard let href = result.nextHref, !href.isEmpty else { return nil }
            return "cursor:\(href)"
        }
        guard result.pages > currentPage + 1 else { return nil }
        let next = result.nextPage > currentPage
            ? result.nextPage
            : currentPage + 1
        return "page:\(next)"
    }

    private static func map(_ error: any Error) -> AppError {
        if let appError = error as? AppError { return appError }
        if error is CancellationError { return .cancelled }
        return .remoteProtocolChanged
    }
}
