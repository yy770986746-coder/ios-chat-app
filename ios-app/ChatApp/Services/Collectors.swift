import Foundation
import SwiftUI
import Combine
import CoreLocation
import CoreBluetooth
import CoreNFC

// MARK: - Current location

final class LocationFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func fetch() async -> CLLocation? {
        await withCheckedContinuation { (cont: CheckedContinuation<CLLocation?, Never>) in
            self.continuation = cont
            manager.requestLocation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                if let c = self?.continuation {
                    self?.continuation = nil
                    c.resume(returning: nil)
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let c = continuation {
            continuation = nil
            c.resume(returning: locations.last)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let c = continuation {
            continuation = nil
            c.resume(returning: nil)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {}
}

// MARK: - BLE scan

final class BLEManager: NSObject, ObservableObject, CBCentralManagerDelegate {
    private var central: CBCentralManager!
    @Published var stateText = "初始化"
    private var found: [String: [String: Any]] = [:]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: stateText = "蓝牙已开启"
        case .poweredOff: stateText = "蓝牙已关闭"
        case .unauthorized: stateText = "蓝牙未授权"
        case .unsupported: stateText = "设备不支持蓝牙"
        case .resetting: stateText = "蓝牙重置中"
        case .unknown: stateText = "蓝牙状态未知"
        @unknown default: stateText = "未知"
        }
    }

    func scan(seconds: TimeInterval) async -> [[String: Any]] {
        found = [:]
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        central.stopScan()
        return Array(found.values)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        var d: [String: Any] = [
            "identifier": peripheral.identifier.uuidString,
            "name": peripheral.name ?? "",
            "rssi": RSSI.intValue,
            "peripheral_state": peripheral.state.rawValue,
            "advertisement_keys": Array(advertisementData.keys),
            "connectable": (advertisementData[CBAdvertisementDataIsConnectable] as? Bool) ?? false
        ]
        if let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String { d["local_name"] = local }
        if let tx = advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber { d["tx_power"] = tx.intValue }
        if let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            d["manufacturer_data_base64"] = manufacturer.base64EncodedString()
        }
        if let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            d["service_uuids"] = services.map { $0.uuidString }
        }
        found[peripheral.identifier.uuidString] = d
    }
}

// MARK: - NFC

final class NFCScanner: NSObject, ObservableObject, NFCNDEFReaderSessionDelegate {
    @Published var status = "待扫描"
    private var session: NFCNDEFReaderSession?
    private var completion: (([[String: Any]]) -> Void)?
    private var collected: [[String: Any]] = []

    func start(completion: @escaping ([[String: Any]]) -> Void) {
        guard NFCNDEFReaderSession.readingAvailable, hasEntitlement("com.apple.developer.nfc.readersession.formats") else {
            status = "设备不支持 NFC"
            completion([])
            return
        }
        self.completion = completion
        collected = []
        status = "请靠近 NFC 标签…"
        let s = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
        s.alertMessage = "请将 iPhone 靠近 NFC 标签"
        session = s
        s.begin()
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        var parsed: [[String: Any]] = []
        for message in messages {
            for record in message.records {
                var item: [String: Any] = [
                    "type_name_format": record.typeNameFormat.rawValue,
                    "type_hex": record.type.map { String(format: "%02x", $0) }.joined(),
                    "identifier_hex": record.identifier.map { String(format: "%02x", $0) }.joined(),
                    "payload_hex": record.payload.map { String(format: "%02x", $0) }.joined(),
                    "payload_length": record.payload.count
                ]
                if let text = String(data: record.payload, encoding: .utf8) {
                    item["payload_utf8"] = text
                }
                parsed.append(item)
            }
        }
        collected = parsed
        DispatchQueue.main.async {
            self.status = "读取到 \(parsed.count) 条 NDEF 记录"
            let cb = self.completion
            self.completion = nil
            cb?(parsed)
        }
    }

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        DispatchQueue.main.async {
            if (error as NSError).code == 200 {
                self.status = "扫描完成"
            } else {
                self.status = "结束：\(error.localizedDescription)"
            }
            if let cb = self.completion {
                self.completion = nil
                cb(self.collected)
            }
        }
    }
}
