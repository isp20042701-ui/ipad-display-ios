import Foundation
import Darwin

protocol StreamClientDelegate: AnyObject {
    func streamDidConnect(mode: String)
    func streamDidDisconnect()
    func streamDidUpdateConfig(width: Int, height: Int, fps: Int)
    func streamDidReceiveH264(_ data: Data)
    func streamDidUpdateCursor(x: Int, y: Int, visible: Bool)
}

final class StreamClient {
    static let usbListenPort: UInt16 = 23456
    static let defaultWifiPort: UInt16 = 23457

    weak var delegate: StreamClientDelegate?

    private var listenFD: Int32 = -1
    private var activeFD: Int32 = -1
    private let sendLock = NSLock()
    private var running = false

    func startUSBListener() {
        guard !running else { return }
        running = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.usbAcceptLoop()
        }
    }

    func connectWiFi(hostPort: String) {
        let trimmed = hostPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parts = trimmed.split(separator: ":")
        let host = String(parts[0])
        let port: UInt16 = (parts.count > 1 ? UInt16(parts[1]) : nil) ?? StreamClient.defaultWifiPort

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.disconnectActive()
            let fd = self.openTCPConnection(host: host, port: port)
            if fd >= 0 {
                self.configureSocket(fd)
                self.runSession(fd: fd, mode: "Wi-Fi (\(host))")
            } else {
                DispatchQueue.main.async {
                    self.delegate?.streamDidDisconnect()
                }
            }
        }
    }

    func disconnectActive() {
        sendLock.lock()
        let fd = activeFD
        activeFD = -1
        sendLock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    func sendInput(action: UInt8, button: UInt8 = 0, xNorm: Double = 0, yNorm: Double = 0, dx: Int16 = 0, dy: Int16 = 0) {
        let xu = UInt16(max(0.0, min(1.0, xNorm)) * 65535.0)
        let yu = UInt16(max(0.0, min(1.0, yNorm)) * 65535.0)
        var pkt = [UInt8](repeating: 0, count: 15)
        pkt[0] = 0x10 // MSG_INPUT
        pkt[1] = 10   // length = 10 (LE u32)
        pkt[5] = action
        pkt[6] = button
        pkt[7] = UInt8(xu & 0xFF)
        pkt[8] = UInt8((xu >> 8) & 0xFF)
        pkt[9] = UInt8(yu & 0xFF)
        pkt[10] = UInt8((yu >> 8) & 0xFF)
        let dxu = UInt16(bitPattern: dx)
        let dyu = UInt16(bitPattern: dy)
        pkt[11] = UInt8(dxu & 0xFF)
        pkt[12] = UInt8((dxu >> 8) & 0xFF)
        pkt[13] = UInt8(dyu & 0xFF)
        pkt[14] = UInt8((dyu >> 8) & 0xFF)
        sendRaw(pkt)
    }

    func sendAck() {
        sendRaw([0x11, 0, 0, 0, 0])
    }

    func requestKeyframe() {
        sendInput(action: 6)
    }

    private func sendRaw(_ bytes: [UInt8]) {
        sendLock.lock()
        let fd = activeFD
        if fd >= 0 {
            _ = bytes.withUnsafeBytes { rawPtr -> Int in
                guard let base = rawPtr.baseAddress else { return -1 }
                var sent = 0
                while sent < bytes.count {
                    let n = Darwin.send(fd, base.advanced(by: sent), bytes.count - sent, 0)
                    if n <= 0 { break }
                    sent += n
                }
                return sent
            }
        }
        sendLock.unlock()
    }

    private func configureSocket(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    private func usbAcceptLoop() {
        while running {
            let sfd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            if sfd < 0 {
                Thread.sleep(forTimeInterval: 1.0)
                continue
            }
            var reuse: Int32 = 1
            setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = StreamClient.usbListenPort.bigEndian
            addr.sin_addr = in_addr(s_addr: 0)

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(sfd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bindRes != 0 || Darwin.listen(sfd, 2) != 0 {
                Darwin.close(sfd)
                Thread.sleep(forTimeInterval: 1.0)
                continue
            }
            listenFD = sfd

            while running {
                var caddr = sockaddr_in()
                var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &caddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(sfd, $0, &clen)
                    }
                }
                if cfd < 0 { break }
                disconnectActive()
                configureSocket(cfd)
                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    self?.runSession(fd: cfd, mode: "USB Кабель")
                }
            }
            Darwin.close(sfd)
        }
    }

    private func openTCPConnection(host: String, port: UInt16) -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &res)
        guard status == 0, let first = res else { return -1 }
        defer { freeaddrinfo(res) }

        let fd = Darwin.socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
        guard fd >= 0 else { return -1 }
        if Darwin.connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen) != 0 {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    private func recvExact(_ fd: Int32, count: Int) -> [UInt8]? {
        if count == 0 { return [] }
        var buf = [UInt8](repeating: 0, count: count)
        var got = 0
        let ok = buf.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            while got < count {
                let n = Darwin.recv(fd, base.advanced(by: got), count - got, 0)
                if n <= 0 { return false }
                got += n
            }
            return true
        }
        return ok ? buf : nil
    }

    private func runSession(fd: Int32, mode: String) {
        sendLock.lock()
        activeFD = fd
        sendLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.delegate?.streamDidConnect(mode: mode)
        }
        requestKeyframe()

        while true {
            guard let hdr = recvExact(fd, count: 5) else { break }
            let mtype = hdr[0]
            let mlen = Int(UInt32(hdr[1]) | (UInt32(hdr[2]) << 8) | (UInt32(hdr[3]) << 16) | (UInt32(hdr[4]) << 24))
            if mlen > 16_000_000 { break }
            guard let payload = recvExact(fd, count: mlen) else { break }

            switch mtype {
            case 0x01: // MSG_CONFIG
                if payload.count >= 6 {
                    let w = Int(UInt16(payload[0]) | (UInt16(payload[1]) << 8))
                    let h = Int(UInt16(payload[2]) | (UInt16(payload[3]) << 8))
                    let fps = Int(UInt16(payload[4]) | (UInt16(payload[5]) << 8))
                    DispatchQueue.main.async { [weak self] in
                        self?.delegate?.streamDidUpdateConfig(width: w, height: h, fps: fps)
                    }
                }
            case 0x02: // MSG_H264
                delegate?.streamDidReceiveH264(Data(payload))
                sendAck()
            case 0x03: // MSG_CURSOR
                if payload.count >= 5 {
                    let x = Int(Int16(bitPattern: UInt16(payload[0]) | (UInt16(payload[1]) << 8)))
                    let y = Int(Int16(bitPattern: UInt16(payload[2]) | (UInt16(payload[3]) << 8)))
                    let vis = payload[4] != 0
                    DispatchQueue.main.async { [weak self] in
                        self?.delegate?.streamDidUpdateCursor(x: x, y: y, visible: vis)
                    }
                }
            default:
                break
            }
        }

        sendLock.lock()
        if activeFD == fd {
            activeFD = -1
        }
        sendLock.unlock()
        Darwin.close(fd)

        DispatchQueue.main.async { [weak self] in
            self?.delegate?.streamDidDisconnect()
        }
    }
}
