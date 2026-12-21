import Foundation
import HealthKit
import Security

/// 是否具备可选 entitlement（HealthKit / NFC / APNs）。
/// 完整版构建返回 true；`NO_SPECIAL_ENTITLEMENTS` 精简版构建返回 false，
/// 用于第三方企业签/超级签（描述文件常缺少这些能力）时避免调用相关 API 出错。
func hasEntitlement(_ key: String) -> Bool {
    #if NO_SPECIAL_ENTITLEMENTS
    return false
    #else
    return true
    #endif
}

// MARK: - JSON utils

func jsonSafe(_ value: Any) -> Any {
    if let d = value as? Double { return d.isFinite ? d : 0 }
    if let f = value as? Float { return f.isFinite ? Double(f) : 0 }
    if let dict = value as? [String: Any] {
        var out: [String: Any] = [:]
        for (k, v) in dict { out[k] = jsonSafe(v) }
        return out
    }
    if let arr = value as? [Any] {
        return arr.map { jsonSafe($0) }
    }
    return value
}

func dateComponentsDict(_ dc: DateComponents) -> [String: Any] {
    var d: [String: Any] = [:]
    if let y = dc.year { d["year"] = y }
    if let m = dc.month { d["month"] = m }
    if let day = dc.day { d["day"] = day }
    if let h = dc.hour { d["hour"] = h }
    if let mi = dc.minute { d["minute"] = mi }
    if let s = dc.second { d["second"] = s }
    if let tz = dc.timeZone?.identifier { d["timezone"] = tz }
    return d
}

// MARK: - sysctl / network helpers

func sysctlString(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return "" }
    return String(cString: buf)
}

func ipAddresses() -> [[String: Any]] {
    var result: [[String: Any]] = []
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
    defer { freeifaddrs(ifaddr) }
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let p = ptr {
        let ifa = p.pointee
        if let addr = ifa.ifa_addr {
            let family = Int32(addr.pointee.sa_family)
            if family == AF_INET || family == AF_INET6 {
                let name = String(cString: ifa.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let len = socklen_t(addr.pointee.sa_len)
                if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    result.append([
                        "interface": name,
                        "family": family == AF_INET ? "ipv4" : "ipv6",
                        "address": String(cString: host)
                    ])
                }
            }
        }
        ptr = ifa.ifa_next
    }
    return result
}

// MARK: - HealthKit type catalogue

enum HealthTypes {
    static let quantityIds: [HKQuantityTypeIdentifier] = [
        .stepCount, .distanceWalkingRunning, .distanceCycling, .flightsClimbed,
        .heartRate, .restingHeartRate, .heartRateVariabilitySDNN,
        .activeEnergyBurned, .basalEnergyBurned,
        .bodyMass, .height, .bodyMassIndex, .bodyFatPercentage, .leanBodyMass,
        .oxygenSaturation, .respiratoryRate, .bodyTemperature,
        .bloodPressureSystolic, .bloodPressureDiastolic, .bloodGlucose,
        .dietaryEnergyConsumed, .dietaryCarbohydrates, .dietaryProtein, .dietaryFatTotal, .dietaryWater,
        .vo2Max, .appleExerciseTime, .appleStandTime,
        .walkingSpeed, .walkingStepLength, .walkingAsymmetryPercentage, .walkingDoubleSupportPercentage,
        .stairAscentSpeed, .stairDescentSpeed,
        .runningSpeed, .runningStrideLength, .runningVerticalOscillation, .runningGroundContactTime,
        .headphoneAudioExposure, .environmentalAudioExposure
    ]

    static let categoryIds: [HKCategoryTypeIdentifier] = [
        .sleepAnalysis, .mindfulSession, .menstrualFlow, .headache
    ]

    static func readTypes() -> Set<HKObjectType> {
        var types = Set<HKObjectType>()
        for id in quantityIds {
            if let t = HKObjectType.quantityType(forIdentifier: id) { types.insert(t) }
        }
        for id in categoryIds {
            if let t = HKObjectType.categoryType(forIdentifier: id) { types.insert(t) }
        }
        types.insert(HKObjectType.workoutType())
        let chars: [HKCharacteristicTypeIdentifier] = [.dateOfBirth, .biologicalSex, .bloodType]
        for id in chars {
            if let t = HKObjectType.characteristicType(forIdentifier: id) { types.insert(t) }
        }
        return types
    }

    static func unit(for id: HKQuantityTypeIdentifier) -> HKUnit {
        switch id {
        case .stepCount, .flightsClimbed:
            return .count()
        case .appleExerciseTime, .appleStandTime:
            return .minute()
        case .distanceWalkingRunning, .distanceCycling, .height, .walkingStepLength, .runningStrideLength:
            return .meter()
        case .walkingSpeed, .runningSpeed, .stairAscentSpeed, .stairDescentSpeed:
            return HKUnit.meter().unitDivided(by: .second())
        case .walkingDoubleSupportPercentage, .walkingAsymmetryPercentage:
            return .percent()
        case .runningVerticalOscillation:
            return .meterUnit(with: .centi)
        case .heartRate, .restingHeartRate, .respiratoryRate:
            return HKUnit.count().unitDivided(by: .minute())
        case .heartRateVariabilitySDNN, .runningGroundContactTime:
            return .secondUnit(with: .milli)
        case .activeEnergyBurned, .basalEnergyBurned, .dietaryEnergyConsumed:
            return .kilocalorie()
        case .bodyMass, .leanBodyMass:
            return .gramUnit(with: .kilo)
        case .bodyMassIndex, .bodyFatPercentage, .oxygenSaturation:
            return .percent()
        case .vo2Max:
            return HKUnit.literUnit(with: .milli)
                .unitDivided(by: .gramUnit(with: .kilo))
                .unitDivided(by: .minute())
        case .bodyTemperature:
            return .degreeCelsius()
        case .bloodPressureSystolic, .bloodPressureDiastolic:
            return .millimeterOfMercury()
        case .bloodGlucose:
            return HKUnit.gramUnit(with: .milli).unitDivided(by: .literUnit(with: .deci))
        case .dietaryCarbohydrates, .dietaryProtein, .dietaryFatTotal:
            return .gram()
        case .dietaryWater:
            return .liter()
        case .headphoneAudioExposure, .environmentalAudioExposure:
            return .decibelAWeightedSoundPressureLevel()
        default:
            return .count()
        }
    }
}
