import AppKit
import ApplicationServices
import Darwin
import Foundation

struct DesktopError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Request: Decodable {
    let operation: String
    let window: String?
    let element: String?
    let screenshot: Bool?
    let text: String?
    let output: String?
    let seconds: Int?
    let fps: Int?
    let region: Region?
}

struct Region: Decodable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

struct Window {
    let id: String
    let number: Int
    let pid: pid_t
    let title: String
    let app: String
    let bounds: CGRect

    var json: [String: Any] {
        ["Id": id, "Title": title, "Pid": pid, "Process": app, "Minimized": false]
    }
}

func listWindows() -> [Window] {
    let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    return records.prefix(500).compactMap { entry in
        guard let number = entry[kCGWindowNumber as String] as? Int,
              let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
              entry[kCGWindowLayer as String] as? Int == 0,
              let rawBounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
              let x = rawBounds["X"], let y = rawBounds["Y"],
              let width = rawBounds["Width"], let height = rawBounds["Height"],
              width > 1, height > 1,
              let process = NSRunningApplication(processIdentifier: pid) else { return nil }
        let app = process.localizedName ?? ""
        let start = Int64((process.launchDate?.timeIntervalSince1970 ?? 0) * 1000)
        let title = entry[kCGWindowName as String] as? String
        return Window(id: "mac:\(number):\(pid):\(start)", number: number, pid: pid,
                      title: title?.isEmpty == false ? title! : app, app: app,
                      bounds: CGRect(x: x, y: y, width: width, height: height))
    }
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}

func geometry(_ element: AXUIElement) -> CGRect? {
    guard let position = attribute(element, kAXPositionAttribute),
          let size = attribute(element, kAXSizeAttribute),
          CFGetTypeID(position) == AXValueGetTypeID(),
          CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
          AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
    return CGRect(origin: point, size: dimensions)
}

func accessibilityRoot(_ window: Window) throws -> AXUIElement {
    guard AXIsProcessTrusted() else {
        throw DesktopError("Allow Accessibility for the launching app in macOS Privacy & Security.")
    }
    let app = AXUIElementCreateApplication(window.pid)
    AXUIElementSetMessagingTimeout(app, 2)
    let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let matching = windows.filter { element in
        guard let rect = geometry(element) else { return false }
        return abs(rect.minX - window.bounds.minX) < 3 &&
            abs(rect.minY - window.bounds.minY) < 3 &&
            abs(rect.width - window.bounds.width) < 3 &&
            abs(rect.height - window.bounds.height) < 3
    }
    if matching.count == 1 { return matching[0] }
    let byTitle = matching.filter { attribute($0, kAXTitleAttribute) as? String == window.title }
    guard byTitle.count == 1, let root = byTitle.first else {
        throw DesktopError("Could not match the visible window to a unique accessibility window.")
    }
    return root
}

func walk(_ root: AXUIElement) -> [(AXUIElement, String, String?)] {
    var result: [(AXUIElement, String, String?)] = [(root, "0", nil)]
    var index = 0
    while index < result.count && result.count < 160 {
        let (element, identifier, _) = result[index]
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for (offset, child) in children.prefix(160 - result.count).enumerated() {
            result.append((child, "\(identifier).\(offset)", identifier))
        }
        index += 1
    }
    return result
}

func editable(_ element: AXUIElement) -> Bool {
    let role = attribute(element, kAXRoleAttribute) as? String ?? ""
    guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
          attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return false }
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
}

func pressable(_ element: AXUIElement) -> Bool {
    var names: CFArray?
    AXUIElementCopyActionNames(element, &names)
    return (names as? [String] ?? []).contains(kAXPressAction)
}

func describe(_ element: AXUIElement, _ identifier: String, _ parent: String?) -> [String: Any] {
    let secure = attribute(element, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
    let enabled = attribute(element, kAXEnabledAttribute) as? Bool ?? true
    let title = attribute(element, kAXTitleAttribute) as? String
        ?? attribute(element, kAXDescriptionAttribute) as? String ?? ""
    let value = secure ? nil : attribute(element, kAXValueAttribute) as? String
    var actions: [String] = []
    if enabled && pressable(element) { actions.append("click") }
    if enabled && editable(element) { actions.append("set_text") }
    let bounds = geometry(element).map { ["X": $0.minX, "Y": $0.minY, "Width": $0.width, "Height": $0.height] }
    return ["Id": identifier, "Parent": parent as Any? ?? NSNull(),
            "Name": secure ? "" : String(title.prefix(4096)),
            "Role": attribute(element, kAXRoleAttribute) as? String ?? "",
            "Enabled": enabled, "Actions": actions,
            "Bounds": bounds as Any? ?? NSNull(),
            "Value": value.map { String($0.prefix(4096)) } as Any? ?? NSNull()]
}

func capture(_ window: Window) throws -> String {
    guard CGPreflightScreenCaptureAccess() else {
        throw DesktopError("Allow Screen Recording for the launching app in macOS Privacy & Security.")
    }
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: output) }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-o", "-l", String(window.number), output.path]
    task.standardOutput = FileHandle.nullDevice
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0, let image = NSImage(contentsOf: output),
          let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        throw DesktopError("macOS did not provide an image for this window.")
    }
    let scale = min(1.0, 1600.0 / Double(max(source.width, source.height)))
    let width = max(1, Int(Double(source.width) * scale))
    let height = max(1, Int(Double(source.height) * scale))
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw DesktopError("Could not allocate the screenshot.")
    }
    context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    guard let preview = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: preview).representation(using: .png, properties: [:]) else {
        throw DesktopError("Could not encode the screenshot.")
    }
    return png.base64EncodedString()
}

func record(_ request: Request) throws -> Never {
    guard CGPreflightScreenCaptureAccess() else {
        throw DesktopError("Allow Screen Recording for the launching app in macOS Privacy & Security.")
    }
    guard let seconds = request.seconds, let fps = request.fps, let output = request.output else {
        throw DesktopError("Missing recording options.")
    }
    var filters = ["pad=ceil(iw/2)*2:ceil(ih/2)*2"]
    if let region = request.region {
        let display = CGMainDisplayID()
        guard region.x >= 0, region.y >= 0,
              region.x + region.width <= CGDisplayPixelsWide(display),
              region.y + region.height <= CGDisplayPixelsHigh(display) else {
            throw DesktopError("Recording region lies outside the primary display.")
        }
        filters.insert("crop=\(region.width):\(region.height):\(region.x):\(region.y):exact=1", at: 0)
    }
    let args = ["/usr/bin/env", "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-n",
                "-f", "avfoundation", "-framerate", String(fps), "-i", "Capture screen 0:none",
                "-t", String(seconds), "-an", "-vf", filters.joined(separator: ","),
                "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
                "-movflags", "+faststart", "-abort_on", "empty_output", output]
    var cArgs = args.map { strdup($0) } + [nil]
    defer { for argument in cArgs { free(argument) } }
    cArgs.withUnsafeMutableBufferPointer { _ = execv("/usr/bin/env", $0.baseAddress!) }
    throw DesktopError("Could not launch FFmpeg.")
}

func dispatch(_ request: Request) throws -> [String: Any] {
    if request.operation == "record" { try record(request) }
    let windows = listWindows()
    if request.operation == "list" { return ["windows": windows.map(\.json)] }
    guard let window = windows.first(where: { $0.id == request.window }) else {
        throw DesktopError("Window is unavailable. Call list_windows again.")
    }

    if request.operation == "observe" {
        var result: [String: Any] = ["window": window.json, "elements": [], "screenshot": NSNull(), "screenshotError": NSNull()]
        do { result["elements"] = try walk(accessibilityRoot(window)).map { describe($0.0, $0.1, $0.2) } }
        catch { result["accessibilityError"] = error.localizedDescription }
        if request.screenshot == true {
            do { result["screenshot"] = try capture(window) }
            catch { result["screenshotError"] = error.localizedDescription }
        }
        return result
    }

    let controls = try walk(accessibilityRoot(window))
    guard let (element, _, _) = controls.first(where: { $0.1 == request.element }),
          attribute(element, kAXEnabledAttribute) as? Bool != false else {
        throw DesktopError("Control is unavailable. Call observe_window again.")
    }
    if request.operation == "click" && pressable(element),
       AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { return ["ok": true] }
    if request.operation == "set_text" && editable(element), let value = request.text,
       AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString) == .success { return ["ok": true] }
    throw DesktopError("The control could not perform that action.")
}

do {
    let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
    let result = try dispatch(request)
    let json = try JSONSerialization.data(withJSONObject: result)
    FileHandle.standardOutput.write(json)
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
