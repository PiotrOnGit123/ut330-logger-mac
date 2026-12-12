import Foundation
import LoggerKit
import SwiftUI

/// User preferences (UserDefaults backed).
@Observable
final class Preferences {
    @ObservationIgnored private let d = UserDefaults.standard

    var displayUnit: TemperatureUnit { didSet { d.set(displayUnit.rawValue, forKey: "displayUnit") } }
    var autoDownload: Bool { didSet { d.set(autoDownload, forKey: "autoDownload") } }
    var autoSyncClock: Bool { didSet { d.set(autoSyncClock, forKey: "autoSyncClock") } }
    var liveUpdates: Bool { didSet { d.set(liveUpdates, forKey: "liveUpdates") } }
    var livePollSeconds: Int { didSet { d.set(livePollSeconds, forKey: "livePollSeconds") } }
    var alarmNotifications: Bool { didSet { d.set(alarmNotifications, forKey: "alarmNotifications") } }
    var showMenuBarItem: Bool { didSet { d.set(showMenuBarItem, forKey: "showMenuBarItem") } }
    var csvSeparator: ExportOptions.Separator { didSet { d.set(csvSeparator.rawValue, forKey: "csvSeparator") } }
    var csvDecimalComma: Bool { didSet { d.set(csvDecimalComma, forKey: "csvDecimalComma") } }
    var csvDateFormat: String { didSet { d.set(csvDateFormat, forKey: "csvDateFormat") } }
    var csvDewPoint: Bool { didSet { d.set(csvDewPoint, forKey: "csvDewPoint") } }
    var pdfIncludeTable: Bool { didSet { d.set(pdfIncludeTable, forKey: "pdfIncludeTable") } }
    var comfortTempLow: Double { didSet { d.set(comfortTempLow, forKey: "comfortTempLow") } }
    var comfortTempHigh: Double { didSet { d.set(comfortTempHigh, forKey: "comfortTempHigh") } }
    var comfortHumLow: Double { didSet { d.set(comfortHumLow, forKey: "comfortHumLow") } }
    var comfortHumHigh: Double { didSet { d.set(comfortHumHigh, forKey: "comfortHumHigh") } }
    var showComfortBand: Bool { didSet { d.set(showComfortBand, forKey: "showComfortBand") } }
    var showThresholds: Bool { didSet { d.set(showThresholds, forKey: "showThresholds") } }
    var showTemperature: Bool { didSet { d.set(showTemperature, forKey: "showTemperature") } }
    var showHumidity: Bool { didSet { d.set(showHumidity, forKey: "showHumidity") } }
    var showDewPoint: Bool { didSet { d.set(showDewPoint, forKey: "showDewPoint") } }
    var splitCharts: Bool { didSet { d.set(splitCharts, forKey: "splitCharts") } }

    init() {
        let d = UserDefaults.standard
        func b(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
        displayUnit = TemperatureUnit(rawValue: d.integer(forKey: "displayUnit")) ?? .celsius
        autoDownload = b("autoDownload", true)
        autoSyncClock = b("autoSyncClock", false)
        liveUpdates = b("liveUpdates", true)
        livePollSeconds = d.object(forKey: "livePollSeconds") == nil ? 5 : max(2, d.integer(forKey: "livePollSeconds"))
        alarmNotifications = b("alarmNotifications", true)
        showMenuBarItem = b("showMenuBarItem", true)
        csvSeparator = ExportOptions.Separator(rawValue: d.string(forKey: "csvSeparator") ?? ",") ?? .comma
        csvDecimalComma = b("csvDecimalComma", false)
        csvDateFormat = d.string(forKey: "csvDateFormat") ?? "yyyy-MM-dd HH:mm:ss"
        csvDewPoint = b("csvDewPoint", false)
        pdfIncludeTable = b("pdfIncludeTable", true)
        comfortTempLow = dbl("comfortTempLow", 18)
        comfortTempHigh = dbl("comfortTempHigh", 26)
        comfortHumLow = dbl("comfortHumLow", 30)
        comfortHumHigh = dbl("comfortHumHigh", 60)
        showComfortBand = b("showComfortBand", false)
        showThresholds = b("showThresholds", true)
        showTemperature = b("showTemperature", true)
        showHumidity = b("showHumidity", true)
        showDewPoint = b("showDewPoint", false)
        splitCharts = b("splitCharts", false)
    }

    var exportOptions: ExportOptions {
        var o = ExportOptions()
        o.unit = displayUnit
        o.separator = csvSeparator
        o.decimalComma = csvDecimalComma
        o.dateFormat = csvDateFormat.trimmingCharacters(in: .whitespaces).isEmpty ? "yyyy-MM-dd HH:mm:ss" : csvDateFormat
        o.includeDewPoint = csvDewPoint
        return o
    }
}

// MARK: - Formatting helpers

enum Fmt {
    static let dateTime: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()
    static let dateTimeShort: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func date(_ d: Date?) -> String { d.map { dateTime.string(from: $0) } ?? "–" }

    static func temp(_ c: Double, _ u: TemperatureUnit, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f %@", u.fromCelsius(c), u.symbol)
    }
    static func tempValue(_ c: Double, _ u: TemperatureUnit, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f", u.fromCelsius(c))
    }
    static func hum(_ h: Double, decimals: Int = 1) -> String { String(format: "%.\(decimals)f %%RH", h) }
    static func duration(_ s: TimeInterval) -> String { Formatters.duration(s) }
}

extension Color {
    static let temperature = Color(red: 0.93, green: 0.33, blue: 0.24)
    static let humidity = Color(red: 0.16, green: 0.50, blue: 0.93)
    static let dewPoint = Color(red: 0.45, green: 0.35, blue: 0.85)
}
