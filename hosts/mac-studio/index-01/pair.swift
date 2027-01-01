#!/usr/bin/swift
import AppKit
import CoreImage.CIFilterBuiltins
import Darwin

// Run explicitly from Terminal. The only argument is the full Tailscale Serve URL.
func validWebhook(_ value: String) -> Bool {
    let pattern = #"\Ahttps://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+ts\.net/index-01\z"#
    return value.utf8.count <= 253 + "https:///index-01".utf8.count
        && value.range(of: pattern, options: .regularExpression) != nil
}

func signingKey(in directory: String) -> Data? {
    // Keep the checked directory open so a rename cannot redirect the second lookup.
    let parent = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
    guard parent >= 0 else { return nil }
    defer { close(parent) }
    var info = stat()
    guard fstat(parent, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else { return nil }
    let file = openat(parent, "signing-secret", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard file >= 0 else { return nil }
    defer { close(file) }
    guard fstat(file, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
          info.st_mode & 0o7777 == 0o600, info.st_nlink == 1, (64...65).contains(info.st_size) else { return nil }
    var bytes = Data(count: 66)
    let n = bytes.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
    guard n == info.st_size, n == 64 || (n == 65 && bytes[64] == 10) else { return nil }
    bytes.count = 64
    guard bytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    return bytes
}

func qrCode(_ message: Data) -> CGImage? {
    let generator = CIFilter.qrCodeGenerator()
    generator.message = message
    generator.correctionLevel = "M"
    guard let image = generator.outputImage,
          let raw = image.cgImage ?? CIContext().createCGImage(image, from: image.extent) else { return nil }
    // Preserve square modules and a white quiet zone even in dark mode.
    let scale = 252 / (raw.width + 8)
    let side = scale * (raw.width + 8)
    guard scale > 0, let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
    canvas.setFillColor(gray: 1, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: side, height: side))
    canvas.interpolationQuality = .none
    canvas.draw(raw, in: CGRect(x: 4 * scale, y: 4 * scale, width: raw.width * scale, height: raw.height * scale))
    return canvas.makeImage()
}

@MainActor
final class PairingWindow: NSWindow {
    override func close() {
        super.close()
        NSApp.terminate(nil)
    }
}

@MainActor
func show(endpoint: CGImage, key: CGImage) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = PairingWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 392),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Index 01 · Versailles"
    window.sharingType = .none
    window.isRestorable = false
    window.isReleasedWhenClosed = false
    let view = NSView(frame: window.contentLayoutRect)
    window.contentView = view
    func label(_ text: String, x: CGFloat, y: CGFloat, bold: Bool = false) {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 14, weight: bold ? .semibold : .regular)
        field.sizeToFit()
        field.setFrameOrigin(NSPoint(x: (x - field.frame.width / 2).rounded(), y: y))
        view.addSubview(field)
    }
    func column(_ title: String, _ code: CGImage, at x: CGFloat) {
        label(title, x: x, y: 352, bold: true)
        let image = NSImageView(image: NSImage(cgImage: code, size: NSSize(width: code.width, height: code.height)))
        image.frame = NSRect(x: x - 126, y: 88, width: 252, height: 252)
        image.imageScaling = .scaleNone
        image.allowsCutCopyPaste = false
        view.addSubview(image)
    }
    column("Webhook URL", endpoint, at: 160)
    column("署名鍵（第三者に見せない）", key, at: 440)
    label("録音のみ（Recording only）　署名 オン　位置情報 オフ　JSON オフ", x: 300, y: 56)
    label("画面共有・録画に注意。90 秒で閉じます。", x: 244, y: 20)
    let button = NSButton(title: "閉じる", target: window, action: #selector(NSWindow.performClose(_:)))
    button.keyEquivalent = "\u{1b}"
    button.frame = NSRect(x: 456, y: 12, width: 100, height: 32)
    view.addSubview(button)
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate()
    let timer = Timer(fireAt: Date(timeIntervalSinceNow: 90), interval: 0, target: window,
                      selector: #selector(NSWindow.performClose(_:)), userInfo: nil, repeats: false)
    RunLoop.main.add(timer, forMode: .common)
    app.run()
}

guard isatty(STDIN_FILENO) == 1, CommandLine.arguments.count == 2, validWebhook(CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("Terminal から HTTPS の Tailscale URL（末尾 /index-01）を指定してください。\n".utf8))
    exit(64)
}
let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/versailles-index")
guard let endpoint = qrCode(Data(CommandLine.arguments[1].utf8)),
      let key = signingKey(in: directory.path).flatMap(qrCode) else {
    FileHandle.standardError.write(Data("QR を生成できません。署名鍵の形式と所有者、権限（ディレクトリ 0700、鍵 0600）を確認してください。\n".utf8))
    exit(1)
}
MainActor.assumeIsolated { show(endpoint: endpoint, key: key) }
