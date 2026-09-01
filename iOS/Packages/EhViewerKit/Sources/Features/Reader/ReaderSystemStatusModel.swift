import Foundation
import SwiftUI

public enum ReaderBatteryState: Equatable, Sendable {
    case unknown
    case unplugged
    case charging
    case full
}

#if canImport(UIKit)
import UIKit

@MainActor
final class ReaderSystemStatusModel: NSObject, ObservableObject {
    @Published private(set) var batteryLevel: Float = -1
    @Published private(set) var batteryState = ReaderBatteryState.unknown

    private var previousMonitoringState: Bool?
    private var isStarted = false

    func start(monitorsBattery: Bool) {
        guard !isStarted else { return }
        isStarted = true
        guard monitorsBattery else { return }
        let device = UIDevice.current
        previousMonitoringState = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(batteryStatusChanged),
            name: UIDevice.batteryLevelDidChangeNotification,
            object: device
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(batteryStatusChanged),
            name: UIDevice.batteryStateDidChangeNotification,
            object: device
        )
        refresh()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        NotificationCenter.default.removeObserver(self)
        if let previousMonitoringState {
            UIDevice.current.isBatteryMonitoringEnabled = previousMonitoringState
            self.previousMonitoringState = nil
        }
    }

    var percentage: Int? {
        ReaderHUDFormatter.batteryPercentage(level: batteryLevel)
    }

    var systemImage: String {
        switch batteryState {
        case .charging: "battery.100percent.bolt"
        case .full: "battery.100percent"
        case .unknown, .unplugged:
            switch percentage ?? 0 {
            case 76...: "battery.100percent"
            case 51...: "battery.75percent"
            case 26...: "battery.50percent"
            case 6...: "battery.25percent"
            default: "battery.0percent"
            }
        }
    }

    @objc private func batteryStatusChanged() {
        refresh()
    }

    private func refresh() {
        let device = UIDevice.current
        batteryLevel = device.batteryLevel
        batteryState = switch device.batteryState {
        case .unplugged: .unplugged
        case .charging: .charging
        case .full: .full
        case .unknown: .unknown
        @unknown default: .unknown
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

#else

@MainActor
final class ReaderSystemStatusModel: ObservableObject {
    @Published private(set) var batteryLevel: Float = -1
    @Published private(set) var batteryState = ReaderBatteryState.unknown

    func start(monitorsBattery: Bool) {}
    func stop() {}

    var percentage: Int? { nil }
    var systemImage: String { "battery.0percent" }
}
#endif
