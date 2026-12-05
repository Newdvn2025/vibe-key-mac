import Foundation
import Darwin
import VibeKeyCore

final class SerialTransport {
    private let queue = DispatchQueue(label: "cn.aigchong.vibekey.usb")
    private var fd: Int32 = -1
    private var reader: DispatchSourceRead?
    private var decoder = WireDecoder()
    private var connectionID = UUID()
    private var packetHandler: ((Packet) -> Void)?
    private var failureHandler: ((String) -> Void)?
    var onPacket: ((Packet) -> Void)?
    var onFailure: ((String) -> Void)?
    static var ports: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("cu.usbmodem") || $0.hasPrefix("cu.usbserial") }
            .map { "/dev/" + $0 }.sorted()
    }
    func connect(_ path: String) {
        let packetHandler = onPacket, failureHandler = onFailure
        queue.async {
            self.closeOnQueue()
            self.packetHandler = packetHandler; self.failureHandler = failureHandler
            guard Self.ports.contains(path) else { self.fail("请选择当前枚举到的 USB 串口"); return }
            let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
            guard fd >= 0 else { self.fail("无法打开串口，请关闭其他占用它的程序"); return }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(fd); self.fail("串口已被占用"); return }
            var options = termios()
            guard tcgetattr(fd, &options) == 0 else { Darwin.close(fd); self.fail("读取串口配置失败"); return }
            cfmakeraw(&options); options.c_cflag |= tcflag_t(CLOCAL | CREAD)
            cfsetspeed(&options, speed_t(B115200))
            guard tcsetattr(fd, TCSANOW, &options) == 0 else { Darwin.close(fd); self.fail("串口配置失败"); return }
            self.fd = fd; self.decoder = WireDecoder()
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
            let token = self.connectionID
            source.setEventHandler { [weak self] in
                guard let self, self.connectionID == token, self.fd == fd else { return }
                self.readAvailable()
            }
            source.setCancelHandler { Darwin.close(fd) }
            self.reader = source; source.resume()
        }
    }
    func disconnect() { queue.async { self.closeOnQueue() } }
    func send(_ packet: Packet) {
        let bytes = packet.encoded()
        queue.async {
            guard self.fd >= 0 else { return }
            var offset = 0
            let deadline = Date().addingTimeInterval(0.5)
            while offset < bytes.count {
                let n = bytes.withUnsafeBytes { Darwin.write(self.fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset) }
                if n > 0 { offset += n; continue }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno == EAGAIN && Date() < deadline {
                    var p = pollfd(fd: self.fd, events: Int16(POLLOUT), revents: 0); _ = poll(&p, 1, 20); continue
                }
                self.fail("USB 写入失败或超时"); return
            }
        }
    }
    private func readAvailable() {
        var bytes = [UInt8](repeating: 0, count: 4096)
        while fd >= 0 {
            let n = Darwin.read(fd, &bytes, bytes.count)
            if n > 0 {
                let previous = decoder.corruptFrames
                let packets = decoder.feed(Data(bytes.prefix(n)))
                if decoder.corruptFrames > previous { fail("收到损坏的 USB 数据，请重新连接"); return }
                for packet in packets { packetHandler?(packet) }
            } else if n < 0 && errno == EINTR { continue }
            else if n < 0 && errno == EAGAIN { return }
            else { fail("设备已断开"); return }
        }
    }
    private func fail(_ reason: String) { closeOnQueue(); failureHandler?(reason) }
    private func closeOnQueue() {
        connectionID = UUID()
        if let reader { reader.setEventHandler {}; reader.cancel() }
        else if fd >= 0 { Darwin.close(fd) }
        reader = nil; fd = -1
    }
}
