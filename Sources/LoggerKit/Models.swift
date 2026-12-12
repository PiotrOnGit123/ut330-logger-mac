import Foundation

// MARK: - Enumerations

public enum TemperatureUnit: Int, Codable, CaseIterable, Sendable, Identifiable {
    case celsius = 0
    case fahrenheit = 1
    public var id: Int { rawValue }
    public var symbol: String { self == .celsius ? "°C" : "°F" }
    public var name: String { self == .celsius ? "Celsius (°C)" : "Fahrenheit (°F)" }

    /// Converts a temperature stored in °C into this unit.
    public func fromCelsius(_ c: Double) -> Double { self == .celsius ? c : c * 1.8 + 32 }
    /// Converts a value in this unit to °C.
    public func toCelsius(_ v: Double) -> Double { self == .celsius ? v : (v - 32) / 1.8 }
    /// Converts a temperature *difference* (e.g. calibration offset) from °C into this unit.
    public func deltaFromCelsius(_ d: Double) -> Double { self == .celsius ? d : d * 1.8 }
}

public enum ReportLanguage: Int, Codable, CaseIterable, Sendable, Identifiable {
    case english = 0
    case chinese = 1
    public var id: Int { rawValue }
    public var name: String { self == .english ? "English" : "Chinese (中文)" }
}

public enum RecordingMode: Int, Codable, CaseIterable, Sendable, Identifiable {
    case normal = 0
    case circulatory = 1
    public var id: Int { rawValue }
    public var name: String { self == .normal ? "Normal (stop when full)" : "Circulatory (overwrite oldest)" }
    public var shortName: String { self == .normal ? "Normal" : "Circulatory" }
}

public enum StartMode: Int, Codable, CaseIterable, Sendable, Identifiable {
    case key = 0
    case software = 1
    case scheduled = 2
    public var id: Int { rawValue }
    public var name: String {
        switch self {
        case .key: return "Key (press ▶ for 3 s)"
        case .software: return "Software (starts when unplugged)"
        case .scheduled: return "Scheduled (fixed date & time)"
        }
    }
    public var shortName: String {
        switch self {
        case .key: return "Key"
        case .software: return "Software"
        case .scheduled: return "Scheduled"
        }
    }
    public init(deviceByte: UInt8) {
        switch deviceByte {
        case 1: self = .software
        case 2: self = .scheduled
        default: self = .key // 0, 3 and 0xFF (factory default) all mean "key"
        }
    }
}

public enum AlarmMode: Int, Codable, CaseIterable, Sendable, Identifiable {
    case single = 1
    case accumulate = 2
    public var id: Int { rawValue }
    public var name: String { self == .single ? "Single" : "Accumulate" }
    public init(deviceByte: UInt8) { self = deviceByte == 2 ? .accumulate : .single }
}

public enum AlarmKind: Int, Codable, CaseIterable, Sendable, Identifiable {
    case temperatureHigh = 0
    case temperatureLow = 1
    case humidityHigh = 2
    case humidityLow = 3
    public var id: Int { rawValue }
    public var isTemperature: Bool { self == .temperatureHigh || self == .temperatureLow }
    public var isHigh: Bool { self == .temperatureHigh || self == .humidityHigh }
    public var name: String {
        switch self {
        case .temperatureHigh: return "High temperature"
        case .temperatureLow: return "Low temperature"
        case .humidityHigh: return "High humidity"
        case .humidityLow: return "Low humidity"
        }
    }
    public var shortName: String {
        switch self {
        case .temperatureHigh: return "Temp ≥"
        case .temperatureLow: return "Temp ≤"
        case .humidityHigh: return "Hum ≥"
        case .humidityLow: return "Hum ≤"
        }
    }
}

/// Logging status as reported by the logger (report byte "stop mode").
public enum RecordStatus: Codable, Hashable, Sendable {
    case idle               // 0 – no record / not started
    case stoppedByKey       // 1
    case memoryFull         // 2
    case recording          // 3
    case stoppedBySoftware  // 4
    case lowBattery         // 5
    case unknown(Int)

    public init(code: UInt8) {
        switch code {
        case 0: self = .idle
        case 1: self = .stoppedByKey
        case 2: self = .memoryFull
        case 3: self = .recording
        case 4: self = .stoppedBySoftware
        case 5: self = .lowBattery
        default: self = .unknown(Int(code))
        }
    }

    public var code: Int {
        switch self {
        case .idle: return 0
        case .stoppedByKey: return 1
        case .memoryFull: return 2
        case .recording: return 3
        case .stoppedBySoftware: return 4
        case .lowBattery: return 5
        case .unknown(let c): return c
        }
    }

    public var isRecording: Bool { self == .recording }

    public var name: String {
        switch self {
        case .idle: return "Not recording"
        case .stoppedByKey: return "Stopped (key)"
        case .memoryFull: return "Stopped (memory full)"
        case .recording: return "Recording"
        case .stoppedBySoftware: return "Stopped (software)"
        case .lowBattery: return "Stopped (low battery)"
        case .unknown(let c): return "Stopped (code \(c))"
        }
    }
}

// MARK: - Settings

public struct AlarmSetting: Codable, Equatable, Sendable {
    public var mode: AlarmMode
    /// Threshold – temperature in °C, humidity in %RH.
    public var threshold: Double
    /// Alarm delay in seconds (0 … 36000).
    public var delaySeconds: Int

    public init(mode: AlarmMode = .single, threshold: Double, delaySeconds: Int = 0) {
        self.mode = mode
        self.threshold = threshold
        self.delaySeconds = delaySeconds
    }
}

/// All user configurable parameters of the logger.
/// Temperatures are always kept in °C (the logger stores them that way).
public struct LoggerSettings: Codable, Equatable, Sendable {
    public var unit: TemperatureUnit = .celsius
    public var reportLanguage: ReportLanguage = .english
    public var deviceID: Int = 0
    public var deviceDescription: String = ""
    public var timeZoneOffsetHours: Int = 0
    public var alarms: [AlarmSetting] = [
        AlarmSetting(threshold: 40), AlarmSetting(threshold: -10),
        AlarmSetting(threshold: 80), AlarmSetting(threshold: 30),
    ]
    public var temperatureAdjust: Double = 0
    public var humidityAdjust: Double = 0
    public var recordingMode: RecordingMode = .normal
    public var intervalSeconds: Int = 60
    public var startDelayMinutes: Int = 0
    public var startMode: StartMode = .key
    public var scheduledStart: Date? = nil
    public var stopWithKey: Bool = true

    public init() {}

    public subscript(alarm kind: AlarmKind) -> AlarmSetting {
        get { alarms[kind.rawValue] }
        set { alarms[kind.rawValue] = newValue }
    }

    // MARK: Limits (from the official manual / software)
    public static let intervalRange = 10...86_400
    public static let startDelayRange = 0...240
    public static let alarmDelayRange = 0...36_000
    public static let adjustRange = -6.0...6.0
    public static let temperatureRange = -30.0...70.0
    public static let humidityRange = 0.0...99.9
    public static let deviceIDRange = 0...255
    public static let descriptionMaxLength = 32
    public static let capacity = 64_000

    /// Returns a list of human readable validation problems (empty when valid).
    /// - Parameter allowPastSchedule: true when the scheduled start is the one already stored on the logger
    ///   (it has fired and started the current recording) and is written back unchanged.
    public func validationErrors(now: Date = Date(), allowPastSchedule: Bool = false) -> [String] {
        var e: [String] = []
        if !Self.intervalRange.contains(intervalSeconds) { e.append("Sampling interval must be between 10 s and 24 h.") }
        if intervalSeconds % 5 != 0 { e.append("Sampling interval must be a multiple of 5 seconds.") }
        if !Self.startDelayRange.contains(startDelayMinutes) { e.append("Start delay must be between 0 and 240 minutes.") }
        if !Self.deviceIDRange.contains(deviceID) { e.append("Device ID must be between 0 and 255.") }
        if deviceDescription.utf8.count > Self.descriptionMaxLength { e.append("Description must be at most \(Self.descriptionMaxLength) characters.") }
        if deviceDescription.contains(where: { !$0.isASCII }) { e.append("Description may only contain plain ASCII characters.") }
        if !Self.adjustRange.contains(temperatureAdjust) { e.append("Temperature adjustment must be between -6.0 and 6.0.") }
        if !Self.adjustRange.contains(humidityAdjust) { e.append("Humidity adjustment must be between -6.0 and 6.0.") }
        if !(-12...14).contains(timeZoneOffsetHours) { e.append("Time zone must be between UTC-12 and UTC+14.") }
        for kind in AlarmKind.allCases {
            let a = self[alarm: kind]
            if !Self.alarmDelayRange.contains(a.delaySeconds) { e.append("\(kind.name): delay must be between 0 s and 10 h.") }
            let r = kind.isTemperature ? Self.temperatureRange : Self.humidityRange
            if !r.contains(a.threshold) { e.append("\(kind.name): threshold out of range.") }
        }
        if self[alarm: .temperatureLow].threshold >= self[alarm: .temperatureHigh].threshold {
            e.append("Low temperature threshold must be lower than the high threshold.")
        }
        if self[alarm: .humidityLow].threshold >= self[alarm: .humidityHigh].threshold {
            e.append("Low humidity threshold must be lower than the high threshold.")
        }
        if startMode == .scheduled {
            if let s = scheduledStart {
                if s <= now && !allowPastSchedule { e.append("The scheduled start time must be in the future.") }
            } else {
                e.append("Choose a scheduled start time.")
            }
        }
        return e
    }
}

// MARK: - Device information

public struct DeviceInfo: Codable, Equatable, Sendable {
    public var model: String
    public var serialNumber: String
    public var deviceTime: Date?
    public var settingTime: Date?
    public var usbSerial: String?

    public init(model: String = "UT330THC", serialNumber: String = "", deviceTime: Date? = nil, settingTime: Date? = nil, usbSerial: String? = nil) {
        self.model = model
        self.serialNumber = serialNumber
        self.deviceTime = deviceTime
        self.settingTime = settingTime
        self.usbSerial = usbSerial
    }
}

/// Summary of the current record as kept by the logger.
public struct RecordReport: Codable, Equatable, Sendable {
    public var count: Int
    public var startTime: Date?
    public var stopTime: Date?
    public var maxTemperature: Double
    public var minTemperature: Double
    public var avgTemperature: Double
    public var maxHumidity: Double
    public var minHumidity: Double
    public var avgHumidity: Double
    public var mkt: Double
    public var startMode: StartMode
    public var status: RecordStatus
    public var intervalSeconds: Int
    public var startDelayMinutes: Int

    public init(count: Int = 0, startTime: Date? = nil, stopTime: Date? = nil,
                maxTemperature: Double = 0, minTemperature: Double = 0, avgTemperature: Double = 0,
                maxHumidity: Double = 0, minHumidity: Double = 0, avgHumidity: Double = 0,
                mkt: Double = 0, startMode: StartMode = .key, status: RecordStatus = .idle,
                intervalSeconds: Int = 60, startDelayMinutes: Int = 0) {
        self.count = count
        self.startTime = startTime
        self.stopTime = stopTime
        self.maxTemperature = maxTemperature
        self.minTemperature = minTemperature
        self.avgTemperature = avgTemperature
        self.maxHumidity = maxHumidity
        self.minHumidity = minHumidity
        self.avgHumidity = avgHumidity
        self.mkt = mkt
        self.startMode = startMode
        self.status = status
        self.intervalSeconds = intervalSeconds
        self.startDelayMinutes = startDelayMinutes
    }

    /// Time of the last record (computed when the logger is still recording,
    /// because its stored stop time is only updated when recording stops).
    public var effectiveStopTime: Date? {
        guard let s = startTime else { return stopTime }
        if status.isRecording || stopTime == nil || (stopTime ?? s) < s {
            return s.addingTimeInterval(Double(max(count - 1, 0) * intervalSeconds))
        }
        return stopTime
    }
}

public struct AlarmResult: Codable, Equatable, Sendable, Identifiable {
    public var kind: AlarmKind
    public var setting: AlarmSetting
    public var count: Int
    public var durationSeconds: Int
    public var triggered: Bool
    public var id: Int { kind.rawValue }

    public init(kind: AlarmKind, setting: AlarmSetting, count: Int, durationSeconds: Int, triggered: Bool) {
        self.kind = kind
        self.setting = setting
        self.count = count
        self.durationSeconds = durationSeconds
        self.triggered = triggered
    }
}

public struct Mark: Codable, Equatable, Sendable, Identifiable, Hashable {
    public var date: Date
    public var temperature: Double
    public var humidity: Double
    public var id: Date { date }
    public init(date: Date, temperature: Double, humidity: Double) {
        self.date = date
        self.temperature = temperature
        self.humidity = humidity
    }
}

/// One logged sample. Temperature in °C, humidity in %RH.
public struct Reading: Equatable, Sendable, Identifiable, Hashable {
    public var index: Int
    public var date: Date
    public var temperature: Double
    public var humidity: Double
    public var id: Int { index }
    public init(index: Int, date: Date, temperature: Double, humidity: Double) {
        self.index = index
        self.date = date
        self.temperature = temperature
        self.humidity = humidity
    }
}

/// Everything read from the logger in one go (except the samples themselves).
public struct DeviceSnapshot: Codable, Equatable, Sendable {
    public var info: DeviceInfo
    public var settings: LoggerSettings
    public var report: RecordReport
    public var alarms: [AlarmResult]
    public var marks: [Mark]
    public var readAt: Date

    public init(info: DeviceInfo, settings: LoggerSettings, report: RecordReport, alarms: [AlarmResult], marks: [Mark], readAt: Date = Date()) {
        self.info = info
        self.settings = settings
        self.report = report
        self.alarms = alarms
        self.marks = marks
        self.readAt = readAt
    }
}
