import CoreBluetooth
import Foundation
import SwiftUI
import VibeKeyCore

/// Vibe Key 的 BLE 传输层：设备作 peripheral，Mac 作 central。
///
/// 与 USB 串口实现同一个 `PacketTransport` 接口：wire 帧（含 CRC32、
/// session、sequence）原样搬运，协议零改动，上层 `Coordinator` 不区分链路。
///
/// 语音在 BLE 上走 ADPCM（0x06，160 字节/20ms = 64 kbps）：
/// 160 + 18 帧头 = 178 字节，正好一个 notification，不需要分片。
final class BleTransport: NSObject, ObservableObject, PacketTransport {
    static let serviceUUID = CBUUID(string: "0000564B-8E7A-4F31-B3A9-5F7C2D1E6B40")
    static let txUUID = CBUUID(string: "0000564C-8E7A-4F31-B3A9-5F7C2D1E6B40")
    static let rxUUID = CBUUID(string: "0000564D-8E7A-4F31-B3A9-5F7C2D1E6B40")

    struct Device: Identifiable, Hashable {
        let id: String
        let name: String
        let rssi: Int
    }

    @Published private(set) var devices: [Device] = []
    @Published private(set) var status = "尚未寻找，点击“寻找设备”开始"
    @Published private(set) var isScanning = false
    @Published private(set) var connectedID: String?
    @Published private(set) var rssi: Int?
    @Published private(set) var writeLimit: Int?
    var onPacket: ((Packet) -> Void)?
    var onFailure: ((String) -> Void)?

    static var addresses: [String] { shared.devices.map(\.id) }
    static let shared = BleTransport()

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var found = [String: CBPeripheral]()
    private var target: String?
    private var decoder = WireDecoder()
    private var scanning = false
    private var scanRequested = false
    private var scanGeneration: UInt64 = 0
    private var intentionalDisconnect = false
    private var windowBytes = 0
    private var windowFrames = 0
    private let queue = DispatchQueue(label: "cn.aigchong.vibekey.ble")
    var isConnected: Bool { peripheral?.state == .connected && tx != nil }

    private override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    static func availabilityText(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn:return "蓝牙已就绪，可以寻找小 V"
        case .poweredOff:return "电脑蓝牙已关闭，请打开后再寻找"
        case .unauthorized:return "蓝牙权限尚未允许，请到系统隐私设置中允许 Vibe Key"
        case .unsupported:return "这台电脑暂不支持此蓝牙连接，可以使用 USB"
        case .resetting:return "蓝牙正在恢复，请稍后再试"
        case .unknown:return "正在准备蓝牙，请稍等"
        @unknown default:return "蓝牙暂时不可用，可以先使用 USB"
        }
    }
    private func publish(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }

    func startScan() {
        queue.async { [weak self] in
            guard let self else { return }
            self.scanRequested = true
            guard self.central.state == .poweredOn else {
                self.publish { self.status = Self.availabilityText(self.central.state) }
                return
            }
            self.beginScan()
        }
    }
    // Always runs on the central queue. An older scan's timeout cannot stop a newer one.
    private func beginScan() {
        scanGeneration &+= 1
        let token = scanGeneration
        central.stopScan();found.removeAll();scanning = true
        publish { self.devices = [];self.isScanning = true;self.status = "正在寻找附近的 VibeKey…（最多15秒）" }
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.scanning, self.scanGeneration == token else { return }
            self.finishScan(report: true)
        }
    }
    private func finishScan(report: Bool) {
        scanRequested = false;scanning = false;scanGeneration &+= 1;central.stopScan()
        publish {
            self.isScanning = false
            if report { self.status = self.devices.isEmpty ? "没有找到设备：请按下方排查提示检查，再重新寻找" : "找到设备，请核对设备屏幕上的名称后连接" }
        }
    }
    func stopScan() {
        queue.async { [weak self] in self?.finishScan(report: true) }
    }
    /// 连接。扫描表里没有时尝试免扫描取回（应用冷启动、锁屏唤醒后靠它回连）。
    func connect(_ address: String) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.central.state == .poweredOn else {
                self.publish { self.status = Self.availabilityText(self.central.state) }
                return
            }
            var device = self.found[address]
            if device == nil, let uuid = UUID(uuidString: address) {
                device = self.central.retrievePeripherals(withIdentifiers: [uuid]).first
            }
            guard let device else {
                self.publish { self.onFailure?("未发现该蓝牙设备，请重新扫描") }
                return
            }
            self.found[address] = device
            self.finishScan(report: false)
            self.intentionalDisconnect = false
            self.target = address
            self.peripheral = device
            self.publish { self.status = "正在连接…" }
            self.central.connect(device, options: nil)
        }
    }
    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.intentionalDisconnect = true
            if let device = self.peripheral { self.central.cancelPeripheralConnection(device) }
            self.reset()
            self.publish { self.connectedID = nil; self.rssi = nil; self.writeLimit = nil; self.status = "已断开" }
        }
    }
    private func reset() {
        peripheral = nil; tx = nil; rx = nil; target = nil
        decoder = WireDecoder()
    }
    func send(_ packet: Packet) {
        let bytes = packet.encoded()
        queue.async { [weak self] in
            guard let self, let device = self.peripheral, let rx, device.state == .connected else { return }
            let limit = max(20, min(device.maximumWriteValueLength(for: .withoutResponse), 512))
            var offset = 0
            // ATT 层不替我们分片：超长帧切成多段顺序写出，对端是流式解码器，天然能拼回来。
            while offset < bytes.count {
                let size = min(limit, bytes.count - offset)
                device.writeValue(Data(bytes[offset..<(offset + size)]), for: rx, type: .withoutResponse)
                offset += size
            }
        }
    }
    /// 每秒读一次信号强度；蓝牙没有连接间隔可查，RSSI 是唯一能看到的链路质量指标。
    func refreshRSSI() {
        queue.async { [weak self] in
            guard let device = self?.peripheral, device.state == .connected else { return }
            device.readRSSI()
        }
    }
    /// 取走上一秒的入站字节数，用于估算真实吞吐。
    func pollTraffic() -> (bytes: Int, frames: Int) {
        queue.sync {
            let snapshot = (windowBytes, windowFrames)
            windowBytes = 0; windowFrames = 0
            return snapshot
        }
    }
}

extension BleTransport: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn && scanRequested { beginScan();return }
        if central.state != .poweredOn {
            scanning = false;scanGeneration &+= 1
            publish { self.isScanning = false }
        }
        let text = Self.availabilityText(central.state)
        publish { self.status = text }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier.uuidString
        found[id] = peripheral
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Vibe Key"
        let device = Device(id: id, name: name, rssi: RSSI.intValue)
        publish {
            if let index = self.devices.firstIndex(where: { $0.id == id }) { self.devices[index] = device }
            else { self.devices.append(device) }
            self.devices.sort { $0.rssi > $1.rssi }
            self.status = "已发现 \(self.devices.count) 台设备"
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        publish { self.status = "已连接，正在发现服务…" }
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        reset()
        publish {
            self.status = "连接失败"
            self.onFailure?("蓝牙连接失败：\(error?.localizedDescription ?? "未知原因")")
        }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        let expected = intentionalDisconnect
        let id = peripheral.identifier.uuidString
        reset()
        publish {
            self.connectedID = nil; self.rssi = nil; self.writeLimit = nil
            self.status = expected ? "已断开" : "连接已断开"
            // 主动断开不该被当成故障；意外断线交给上层决定是否重连。
            if !expected { self.onFailure?(error?.localizedDescription ?? "蓝牙已断开") }
        }
        _ = id
    }
}

extension BleTransport: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            publish { self.onFailure?("设备没有 Vibe Key 服务，可能不是配套固件") }
            return
        }
        peripheral.discoverCharacteristics([Self.txUUID, Self.rxUUID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral else { return }
        tx = service.characteristics?.first(where: { $0.uuid == Self.txUUID })
        rx = service.characteristics?.first(where: { $0.uuid == Self.rxUUID })
        guard let tx, rx != nil else {
            publish { self.onFailure?("未找到通知特征，请升级设备固件到 0.3.0 以上") }
            return
        }
        let limit = peripheral.maximumWriteValueLength(for: .withoutResponse)
        publish { self.writeLimit = limit }
        peripheral.setNotifyValue(true, for: tx)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, characteristic.isNotifying else {
            publish { self.onFailure?("订阅通知失败：\(error?.localizedDescription ?? "未知原因")") }
            return
        }
        let id = peripheral.identifier.uuidString
        publish {
            self.connectedID = id
            self.status = "蓝牙已连接"
        }
        peripheral.readRSSI()
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        windowBytes += data.count
        // 解码器是流式字节解析器：一帧被拆在多个 notification 里也能自然拼回。
        let packets = decoder.feed(data)
        windowFrames += packets.count
        for packet in packets { publish { self.onPacket?(packet) } }
        if decoder.corruptFrames > 0 {
            let count = decoder.corruptFrames
            decoder = WireDecoder()
            publish { self.onFailure?("蓝牙链路出现 \(count) 个损坏帧，已重新同步") }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        let value = RSSI.intValue
        publish { self.rssi = value }
    }
}
