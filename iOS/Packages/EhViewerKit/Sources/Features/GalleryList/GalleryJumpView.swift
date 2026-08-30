import Domain
import Foundation
import SwiftUI

public struct GalleryJumpView: View {
    private enum CursorMode: String, CaseIterable {
        case relative = "相对时间"
        case date = "指定日期"
    }

    @Environment(\.dismiss) private var dismiss
    @State private var pageText = ""
    @State private var cursorMode = CursorMode.relative
    @State private var relative = GalleryRelativeDateJump.oneDay
    @State private var date = Date()
    @State private var validationMessage: String?

    private let style: GalleryPaginationStyle
    private let onPage: (Int) -> Void
    private let onDate: (GalleryDateJump) -> Void

    public init(
        style: GalleryPaginationStyle,
        onPage: @escaping (Int) -> Void,
        onDate: @escaping (GalleryDateJump) -> Void
    ) {
        self.style = style
        self.onPage = onPage
        self.onDate = onDate
        if case let .numbered(current, _) = style {
            _pageText = State(initialValue: String(current))
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                switch style {
                case let .numbered(current, total):
                    Section("页码") {
                        TextField("1…\(total)", text: $pageText)
                        Text("当前第 \(current) 页，共 \(total) 页")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case let .cursor(resultCount):
                    Section("日期跳转") {
                        Picker("方式", selection: $cursorMode) {
                            ForEach(CursorMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        if cursorMode == .relative {
                            Picker("回到", selection: $relative) {
                                ForEach(GalleryRelativeDateJump.allCases, id: \.self) { value in
                                    Text(value.title).tag(value)
                                }
                            }
                        } else {
                            DatePicker(
                                "选择日期",
                                selection: $date,
                                in: minimumDate...Date(),
                                displayedComponents: .date
                            )
                        }

                        if let resultCount {
                            Text("当前搜索约有 \(resultCount) 项结果")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .none:
                    ContentUnavailableView("无法跳转", systemImage: "calendar.badge.exclamationmark")
                }

                if let validationMessage {
                    Text(validationMessage)
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }
            .navigationTitle("跳转")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("前往", action: submit)
                        .disabled(style == .none)
                }
            }
        }
    }

    private func submit() {
        validationMessage = nil
        switch style {
        case let .numbered(_, total):
            guard let page = Int(pageText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  page > 0, page <= total else {
                validationMessage = "请输入 1 到 \(total) 之间的页码。"
                return
            }
            onPage(page)
        case .cursor:
            if cursorMode == .relative {
                onDate(.relative(relative))
            } else {
                let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
                guard let year = components.year,
                      let month = components.month,
                      let day = components.day else {
                    validationMessage = "无法读取所选日期。"
                    return
                }
                onDate(.date(GalleryCalendarDate(year: year, month: month, day: day)))
            }
        case .none:
            return
        }
        dismiss()
    }

    private var minimumDate: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2007, month: 4, day: 20))
            ?? Date.distantPast
    }
}

private extension GalleryRelativeDateJump {
    var title: String {
        switch self {
        case .oneDay: "1 天前"
        case .threeDays: "3 天前"
        case .oneWeek: "1 周前"
        case .twoWeeks: "2 周前"
        case .oneMonth: "1 个月前"
        case .sixMonths: "6 个月前"
        case .oneYear: "1 年前"
        case .twoYears: "2 年前"
        }
    }
}
