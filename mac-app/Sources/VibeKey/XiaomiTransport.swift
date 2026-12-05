import Foundation
import CoreBluetooth
import VibeKeyCore

/// Adapts HID + ATVV to the existing ordered Vibe Key audio session pipeline.
/// All state and CoreBluetooth callbacks use the main queue.
final class XiaomiTransport: NSObject, PacketTransport, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Device: Identifiable { let id:String;let name:String }
    static var addresses:[String] { [] }
    var onPacket:((Packet)->Void)?
    var onFailure:((String)->Void)?
    var onUIChange:(()->Void)?
    var onConnected:((String)->Void)?
    var onGesture:((XiaomiKey,KeyGesture)->Void)?
    var voiceEnabled=true
    private(set) var status="先在 macOS 蓝牙设置中配对遥控器"
    private(set) var keyStatus="尚未连接按键"
    private(set) var devices=[Device]()
    private(set) var lastKey:XiaomiKey?
    private(set) var pressedKeys=Set<XiaomiKey>()
    private var central:CBCentralManager!
    private var peripheral:CBPeripheral?
    private var tx:CBCharacteristic?
    private var audioCharacteristic:CBCharacteristic?
    private var controlCharacteristic:CBCharacteristic?
    private var subscriptions=Set<CBUUID>()
    private var capabilities:ATVV.Capabilities?
    private var decoder=ATVVAudio()
    private var active=false
    private var session:UInt32=0
    private var sequence:UInt32=0
    private var remoteSession:UInt8=0
    private var boot:UInt32=1
    private var wantConnection=false
    private var target:String?
    private var ready=false
    private var handshakeRequested=false
    private var timer:Timer?
    private var gestures=RemoteGestures()
    private let hid=XiaomiHID()
    var inputMonitoringPermitted:Bool { hid.permitted }
    override convenience init() { self.init(startBluetooth:true) }
    init(startBluetooth:Bool) {
        super.init();if startBluetooth { central=CBCentralManager(delegate:self,queue:.main) }
        hid.onKey={ [weak self] key,down in self?.handleKey(key,down:down) }
        hid.onStatus={ [weak self] text in self?.keyStatus=text;self?.onUIChange?() }
        hid.onRemoved={ [weak self] in self?.gestures.reset() }
    }
    func handleKey(_ key:XiaomiKey,down:Bool) {
        let wasDown=pressedKeys.contains(key)
        if down { pressedKeys.insert(key);lastKey=key } else { pressedKeys.remove(key) }
        onUIChange?()
        if key == .voice && voiceEnabled {
            if down && !wasDown { requestVoice() }
            // ATVV STOP is authoritative; allow audio already in flight to arrive first.
            if !down && wasDown {
                let id=session
                DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in
                    guard let self,self.active,self.session==id else { return };self.endVoice()
                }
            }
            return
        }
        if let gesture=gestures.event(key,down:down,now:ProcessInfo.processInfo.systemUptime) { onGesture?(key,gesture) }
    }
    private func requestVoice() {
        guard ready,voiceEnabled,!active else { return }
        session=UInt32.random(in:1...UInt32.max);sequence=0;decoder=ATVVAudio(frameBytes:capabilities?.frameBytes ?? 120)
        active=true;status="语音键已触发，正在准备豆包输入";onUIChange?()
        onPacket?(Packet(PacketType.button,session:session,payload:Data([2,1])))
    }
    private func endVoice() {
        guard active else { return }
        if decoder.hasPartialFrame { abort("小米音频尾包不完整");return }
        let id=session;let count=sequence;closeMicrophone();onPacket?(Packet(PacketType.voiceEnd,session:id,sequence:count))
        status="小米蓝牙 2 Pro 已连接 · 语音已就绪";onUIChange?()
    }
    func requestInputPermission() { hid.requestPermission() }
    func refreshKeys() { hid.stop();hid.start();onUIChange?() }
    func connect(_ address:String) {
        disconnect();wantConnection=true;target=address.isEmpty ? nil : address;status="正在寻找已配对的小米遥控器…";hid.start()
        if central.state == .poweredOn { findRemote() } else { status=BleTransport.availabilityText(central.state);onUIChange?() }
        timer=Timer(timeInterval:0.05,repeats:true) { [weak self] _ in
            guard let self else { return }
            for key in self.gestures.advance(now:ProcessInfo.processInfo.systemUptime) { self.onGesture?(key,.long) }
        }
        if let timer { RunLoop.main.add(timer,forMode:.common) }
    }
    func disconnect() {
        pressedKeys.removeAll();wantConnection=false;ready=false;timer?.invalidate();timer=nil;gestures.reset();central.stopScan()
        if let p=peripheral { closeMicrophone();p.delegate=nil;central.cancelPeripheralConnection(p) }
        peripheral=nil;tx=nil;capabilities=nil;subscriptions.removeAll();handshakeRequested=false
        hid.stop();status="小米遥控器已断开";onUIChange?()
    }
    private func findRemote() {
        let paired=central.retrieveConnectedPeripherals(withServices:[CBUUID(string:ATVV.service)])
        if let target,let uuid=UUID(uuidString:target),let p=central.retrievePeripherals(withIdentifiers:[uuid]).first { attach(p);return }
        if paired.count==1,let p=paired.first { attach(p);return }
        if paired.count>1 { devices=paired.map { Device(id:$0.identifier.uuidString,name:$0.name ?? "MI RC") };status="找到多台遥控器，请选择";onUIChange?();return }
        central.scanForPeripherals(withServices:[CBUUID(string:ATVV.service)],options:nil)
        status="正在寻找小米遥控器，请按任意键唤醒";onUIChange?()
    }
    private func attach(_ p:CBPeripheral) {
        central.stopScan();peripheral=p;p.delegate=self;boot=UInt32.random(in:1...UInt32.max)
        status="正在连接 \(p.name ?? "小米遥控器")…";central.connect(p,options:nil);onUIChange?()
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        if central.state == .poweredOn, wantConnection { findRemote() }
        else if central.state != .poweredOn { status=BleTransport.availabilityText(central.state);if ready { fail(status) };onUIChange?() }
    }
    func centralManager(_ central:CBCentralManager,didDiscover p:CBPeripheral,advertisementData:[String:Any],rssi:NSNumber) {
        guard wantConnection,peripheral == nil else { return }
        let item=Device(id:p.identifier.uuidString,name:p.name ?? "MI RC")
        if !devices.contains(where:{$0.id==item.id}) { devices.append(item);onUIChange?() }
        if target == nil || target==item.id { attach(p) }
    }
    func centralManager(_ central:CBCentralManager,didConnect p:CBPeripheral) {
        guard peripheral === p else { return };p.discoverServices([CBUUID(string:ATVV.service),CBUUID(string:"180F")])
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect p:CBPeripheral,error:Error?) { guard peripheral === p else { return };fail(error?.localizedDescription ?? "小米遥控器连接失败") }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral p:CBPeripheral,error:Error?) {
        guard peripheral === p else { return };fail(error?.localizedDescription ?? "小米遥控器断开，正在等待回连")
    }
    func peripheral(_ p:CBPeripheral,didDiscoverServices error:Error?) {
        guard peripheral === p else { return }
        guard error == nil,let service=p.services?.first(where:{$0.uuid==CBUUID(string:ATVV.service)}) else { fail("没有找到小米遥控器的语音服务，请先完成系统配对");return }
        p.discoverCharacteristics(nil,for:service)
        if let battery=p.services?.first(where:{$0.uuid==CBUUID(string:"180F")}) { p.discoverCharacteristics([CBUUID(string:"2A19")],for:battery) }
    }
    func peripheral(_ p:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {
        guard peripheral === p else { return }
        if service.uuid==CBUUID(string:"180F") { if let c=service.characteristics?.first { p.readValue(for:c) };return }
        guard error == nil else { fail("小米语音服务发现失败");return }
        tx=service.characteristics?.first { $0.uuid==CBUUID(string:ATVV.tx) }
        audioCharacteristic=service.characteristics?.first { $0.uuid==CBUUID(string:ATVV.audio) }
        controlCharacteristic=service.characteristics?.first { $0.uuid==CBUUID(string:ATVV.control) }
        guard tx != nil,let audioCharacteristic,let controlCharacteristic else { fail("小米语音特征不完整");return }
        p.setNotifyValue(true,for:audioCharacteristic);p.setNotifyValue(true,for:controlCharacteristic)
    }
    func peripheral(_ p:CBPeripheral,didUpdateNotificationStateFor c:CBCharacteristic,error:Error?) {
        guard peripheral === p else { return }
        guard error == nil,c.isNotifying else { fail("小米语音订阅失败，请检查蓝牙权限");return }
        subscriptions.insert(c.uuid)
        if subscriptions.contains(CBUUID(string:ATVV.audio)),subscriptions.contains(CBUUID(string:ATVV.control)),!handshakeRequested { handshakeRequested=true;write(ATVV.getCapabilities) }
    }
    func peripheral(_ p:CBPeripheral,didWriteValueFor characteristic:CBCharacteristic,error:Error?) { guard peripheral === p else { return };if let error { fail("小米语音命令失败：\(error.localizedDescription)") } }
    func peripheral(_ p:CBPeripheral,didUpdateValueFor c:CBCharacteristic,error:Error?) {
        guard peripheral === p,error == nil,let data=c.value else { return }
        if c.uuid==CBUUID(string:ATVV.control) { control(data) }
        else if c.uuid==CBUUID(string:ATVV.audio),active {
            do { for pcm in try decoder.feed(data) {
                var offset=0
                while offset<pcm.count { let n=min(640,pcm.count-offset);onPacket?(Packet(PacketType.audio,session:session,sequence:sequence,payload:pcm.subdata(in:offset..<offset+n)));sequence &+= 1;offset+=n }
            } } catch { abort(error.localizedDescription) }
        }
        else if c.uuid==CBUUID(string:"2A19"),let level=data.first,level<=100 { battery=level;if ready { hello() } }
    }
    private var battery:UInt8=255
    private func hello() { onPacket?(Packet(PacketType.hello,session:boot,payload:Data([1,battery,1])+Data("VibeKey/2".utf8))) }
    func heartbeat() { if ready { hello() } }
    func control(_ data:Data) {
        guard let op=data.first else { return };let b=[UInt8](data)
        switch op {
        case 0x0b:
            guard let caps=ATVV.Capabilities(data:data) else { fail("此遥控器未提供支持的 16kHz 语音格式");return }
            capabilities=caps;ready=true;if let peripheral { onConnected?(peripheral.identifier.uuidString) };status="小米蓝牙 2 Pro 已连接 · 语音已就绪";hello();onUIChange?()
        case 0x08:
            requestVoice()
        case 0x04:
            guard active else { return };remoteSession=b.count>=4 ? b[3] : 0
        case 0x0a:
            guard active else { return };do { try decoder.sync(data) } catch { abort(error.localizedDescription) }
        case 0x00:
            endVoice()
        default:break
        }
    }
    func send(_ packet:Packet) {
        guard ready else { return }
        if packet.type==PacketType.voiceReady,packet.session==session,active,let capabilities { write(capabilities.open) }
        else if packet.type==PacketType.error { closeMicrophone() }
    }
    private func write(_ data:Data) {
        guard let p=peripheral,let tx else { return }
        p.writeValue(data,for:tx,type:tx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse)
    }
    private func closeMicrophone() {
        guard active else { return };active=false
        if let capabilities { write(capabilities.close(session:remoteSession)) }
    }
    private func abort(_ reason:String) {
        let id=session;closeMicrophone();onPacket?(Packet(PacketType.voiceAbort,session:id));status=reason;onUIChange?()
    }
    private func fail(_ reason:String) { status=reason;ready=false;onFailure?(reason);onUIChange?() }
}
