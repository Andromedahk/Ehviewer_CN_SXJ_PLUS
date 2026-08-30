import Domain
import SwiftUI

public struct HistoryView: View {
    private let repository: any LibraryRepository
    private let onSelect: (Gallery) -> Void

    public init(
        repository: any LibraryRepository,
        onSelect: @escaping (Gallery) -> Void = { _ in }
    ) {
        self.repository = repository
        self.onSelect = onSelect
    }

    public var body: some View {
        LocalLibraryCollectionView(
            section: .history,
            repository: repository,
            onSelect: onSelect
        )
    }
}
