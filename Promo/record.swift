// Records the Pasteup promo scenes and screenshots with real mouse and keyboard input. Run it through take.sh,
// which prepares the demo data and the apps, and puts everything back afterwards.
//
//   record check                                    Fails if a permission is missing or the display doesn't fit.
//   record release                                  Lets go of the mouse button and keys after a killed take.
//   record layout                                   Prints the spreadsheet's window bounds, then the bounds of a
//                                                   larger window for building the document.
//   record hero <folder> <message.txt> <TextEdit pid>  Copies four values from the message into the spreadsheet.
//   record arrange <folder>                         Reorders a clip and drags another one out to delete it.
//   record stills <folder>                          Captures picker.png, saved.png and settings.png.
//
// The scenes write raw.mov and events.json into the folder. events.json also says what the caption bar shows and
// when: nothing is ever drawn on top of the recording, so nobody can take a caption for a part of the app.
import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

struct Failure: Error, CustomStringConvertible {
	let description: String

	init(_ description: String) {
		self.description = description
	}
}

// MARK: - Layout

/// Everything is placed around the center of the visible frame, because that's where Pasteup opens its picker.
/// All rects use global screen coordinates (origin at the top left of the main display) unless noted.
struct Layout {
	static let pickerSize = CGSize(width: 560, height: 440)

	let displayID = CGMainDisplayID()
	let display: CGRect
	let visible: CGRect

	init() throws {
		guard let screen = NSScreen.screens.first else {
			throw Failure("No display is active.")
		}
		guard screen.backingScaleFactor == 2 else {
			throw Failure("The main display isn't a Retina display; the recording would be blurry.")
		}
		display = CGDisplayBounds(displayID)
		visible = CGRect(
			x: screen.visibleFrame.minX,
			y: screen.frame.maxY - screen.visibleFrame.maxY,
			width: screen.visibleFrame.width,
			height: screen.visibleFrame.height
		)
		for (name, rect) in [("recorded area", heroRegion), ("spreadsheet", sheetWindow), ("pointer's resting place", CGRect(origin: restPoint, size: .zero))]
		where !visible.contains(rect) {
			throw Failure("The \(name) \(rect) doesn't fit the visible part of the main display, \(visible).")
		}
	}

	private func around(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
		CGRect(x: visible.midX.rounded() + x, y: visible.midY.rounded() + y, width: width, height: height)
	}

	var picker: CGRect { around(-280, -220, 560, 440) }

	/// The 16:9 area recorded for the hero scene. compose.sh crops it for the README animation and for the videos.
	var heroRegion: CGRect { around(-640, -312, 1280, 720) }
	/// Wider than the picker, so its window buttons stay visible next to it.
	var noteWindow: CGRect { around(-360, -228, 720, 324) }
	/// The table starts just below the picker, so the row being filled is always visible.
	var sheetWindow: CGRect { around(-390, 106, 780, 320) }
	/// Room for Numbers' toolbar and inspector while the document is built.
	var buildWindow: CGRect { around(-660, -400, 1320, 760) }
	/// Where the pointer waits during the pastes: below the spreadsheet, outside every crop.
	var restPoint: CGPoint { around(0, 450, 0, 0).origin }

	/// More room on the right, for the "Release to delete" badge next to the pointer.
	var arrangeRegion: CGRect { around(-330, -240, 800, 480) }

	/// A row of the picker (0-based), from PickerView: a 44 pt header, a divider and 6 pt of padding,
	/// then rows of 44 pt with 2 pt between them.
	func pickerRow(_ index: Int) -> CGRect {
		CGRect(x: picker.minX + 6, y: picker.minY + 51 + CGFloat(index) * 46, width: picker.width - 12, height: 44)
	}
}

// MARK: - Input

func pause(_ seconds: Double) async {
	try? await Task.sleep(for: .seconds(seconds))
}

func ease(_ progress: Double) -> Double {
	progress < 0.5 ? 4 * pow(progress, 3) : 1 - pow(-2 * progress + 2, 3) / 2
}

/// Real mouse and keyboard events, posted where the hardware's would be.
@MainActor
enum Input {
	struct Modifier {
		let keyCode: Int
		let flag: CGEventFlags
	}

	static let command = Modifier(keyCode: kVK_Command, flag: .maskCommand)
	static let control = Modifier(keyCode: kVK_Control, flag: .maskControl)

	private static let source = CGEventSource(stateID: .hidSystemState)
	private static var lastPosted: CGPoint?

	static var pointer: CGPoint {
		CGEvent(source: nil)?.location ?? .zero
	}

	/// Someone else moving the mouse would send the next click or drag to the wrong place.
	static func checkUntouched() throws {
		guard let lastPosted else { return }
		let pointer = pointer
		guard hypot(pointer.x - lastPosted.x, pointer.y - lastPosted.y) <= 3 else {
			throw Failure("The mouse was moved during the take: it's at \(pointer), not at \(lastPosted).")
		}
	}

	private static func post(_ type: CGEventType, at point: CGPoint) {
		let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
		if type != .mouseMoved {
			event?.setIntegerValueField(.mouseEventClickState, value: 1)
		}
		event?.post(tap: .cghidEventTap)
		lastPosted = point
	}

	/// Follows a path from the pointer to `target`, on the clock, so the duration doesn't drift.
	private static func follow(_ type: CGEventType, to target: CGPoint, duration: Double, arc: CGFloat) async {
		let start = pointer
		let distance = hypot(target.x - start.x, target.y - start.y)
		let normal = distance > 0 ? CGPoint(x: -(target.y - start.y) / distance, y: (target.x - start.x) / distance) : .zero
		let began = CACurrentMediaTime()
		while true {
			let progress = min(1, (CACurrentMediaTime() - began) / duration)
			let eased = ease(progress)
			let bulge = sin(progress * .pi) * arc
			post(type, at: CGPoint(
				x: start.x + (target.x - start.x) * eased + normal.x * bulge,
				y: start.y + (target.y - start.y) * eased + normal.y * bulge
			))
			if progress >= 1 { break }
			await pause(1.0 / 120)
		}
		// The window server moves the pointer a moment after the event is posted.
		for _ in 0..<60 {
			let pointer = pointer
			if hypot(pointer.x - target.x, pointer.y - target.y) <= 1 { return }
			await pause(0.005)
		}
	}

	/// Moves the pointer along a slightly curved path, like a hand would.
	static func move(to target: CGPoint, duration: Double) async throws {
		try checkUntouched()
		let start = pointer
		await follow(.mouseMoved, to: target, duration: duration, arc: min(30, hypot(target.x - start.x, target.y - start.y) * 0.06))
	}

	static func mouseDown() throws {
		try checkUntouched()
		post(.leftMouseDown, at: lastPosted ?? pointer)
	}

	static func drag(to target: CGPoint, duration: Double) async {
		await follow(.leftMouseDragged, to: target, duration: duration, arc: 0)
	}

	static func mouseUp() {
		post(.leftMouseUp, at: lastPosted ?? pointer)
	}

	static func click() async throws {
		try mouseDown()
		await pause(0.07)
		mouseUp()
	}

	/// Presses a key with modifiers, holding the modifier keys down around it like a person does.
	static func press(_ keyCode: Int, modifiers: [Modifier] = []) async {
		var flags: CGEventFlags = []
		for modifier in modifiers {
			flags.insert(modifier.flag)
			post(modifier.keyCode, down: true, flags: flags)
		}
		post(keyCode, down: true, flags: flags)
		await pause(0.05)
		post(keyCode, down: false, flags: flags)
		for modifier in modifiers.reversed() {
			flags.remove(modifier.flag)
			post(modifier.keyCode, down: false, flags: flags)
		}
	}

	/// Lets go of everything a scene may be holding down when it's interrupted.
	static func release() {
		if CGEventSource.buttonState(.combinedSessionState, button: .left) {
			post(.leftMouseUp, at: pointer)
		}
		for keyCode in [kVK_ANSI_V, kVK_ANSI_C, kVK_Command, kVK_Control]
		where CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode)) {
			post(keyCode, down: false, flags: [])
		}
	}

	private static func post(_ keyCode: Int, down: Bool, flags: CGEventFlags) {
		let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down)
		event?.flags = flags
		event?.post(tap: .cghidEventTap)
	}
}

// MARK: - Windows and accessibility

struct WindowInfo {
	let id: CGWindowID
	let pid: pid_t
	let owner: String
	let layer: Int
	let title: String
	let frame: CGRect

	/// The windows on screen, front to back.
	static func onScreen() -> [WindowInfo] {
		let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
		return windows.compactMap { window in
			guard let id = window[kCGWindowNumber as String] as? CGWindowID,
			      let pid = window[kCGWindowOwnerPID as String] as? pid_t,
			      let layer = window[kCGWindowLayer as String] as? Int,
			      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
			      let frame = CGRect(dictionaryRepresentation: bounds)
			else { return nil }
			let owner = window[kCGWindowOwnerName as String] as? String ?? ""
			return WindowInfo(id: id, pid: pid, owner: owner, layer: layer, title: window[kCGWindowName as String] as? String ?? "", frame: frame)
		}
	}
}

/// The parts of the Accessibility API the scenes need.
struct Element {
	let element: AXUIElement

	init(_ element: AXUIElement) {
		self.element = element
	}

	init(pid: pid_t) {
		element = AXUIElementCreateApplication(pid)
	}

	func value(_ attribute: String) -> CFTypeRef? {
		var value: CFTypeRef?
		return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
	}

	func string(_ attribute: String) -> String? {
		value(attribute) as? String
	}

	func child(_ attribute: String) -> Element? {
		guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
		return Element(value as! AXUIElement)
	}

	var children: [Element] {
		(value(kAXChildrenAttribute) as? [AXUIElement] ?? []).map(Element.init)
	}

	func first(where matches: (Element) -> Bool) -> Element? {
		if matches(self) { return self }
		for child in children {
			if let match = child.first(where: matches) { return match }
		}
		return nil
	}

	func set(_ attribute: String, to value: CFTypeRef) throws {
		let result = AXUIElementSetAttributeValue(element, attribute as CFString, value)
		guard result == .success else {
			throw Failure("Setting \(attribute) through Accessibility failed (\(result.rawValue)).")
		}
	}

	var frame: CGRect? {
		guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute) else { return nil }
		var frame = CGRect.zero
		AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin)
		AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
		return frame
	}

	func setFrame(_ frame: CGRect) throws {
		var frame = frame
		try set(kAXPositionAttribute, to: AXValueCreate(.cgPoint, &frame.origin)!)
		try set(kAXSizeAttribute, to: AXValueCreate(.cgSize, &frame.size)!)
	}

	/// Where a range of the text is on screen.
	func bounds(of range: NSRange) throws -> CGRect {
		var textRange = CFRange(location: range.location, length: range.length)
		var value: CFTypeRef?
		let result = AXUIElementCopyParameterizedAttributeValue(
			element, kAXBoundsForRangeParameterizedAttribute as CFString, AXValueCreate(.cfRange, &textRange)!, &value
		)
		guard result == .success, let value else {
			throw Failure("Accessibility doesn't say where the text is (\(result.rawValue)).")
		}
		var bounds = CGRect.zero
		AXValueGetValue(value as! AXValue, .cgRect, &bounds)
		return bounds
	}
}

@MainActor
func requireFrontmost(_ pid: pid_t) throws {
	guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid else {
		throw Failure("\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "Another app") came to the front during the take.")
	}
}

/// Clicks would go to the wrong app if another window covers the point.
@MainActor
func requireWindow(of pid: pid_t, at point: CGPoint) throws {
	let window = WindowInfo.onScreen().first { $0.layer == 0 && $0.frame.contains(point) }
	guard let window, window.pid == pid else {
		throw Failure("A window of \(window?.owner ?? "nobody") is in front at \(point).")
	}
}

@MainActor
func bringToFront(_ pid: pid_t, window title: String) async throws {
	let app = Element(pid: pid)
	try app.set(kAXFrontmostAttribute, to: kCFBooleanTrue)
	guard let window = (app.value(kAXWindowsAttribute) as? [AXUIElement] ?? []).map(Element.init)
		.first(where: { $0.string(kAXTitleAttribute)?.hasPrefix(title) == true })
	else {
		throw Failure("There's no window titled \(title)….")
	}
	// Windows of different processes are ordered independently, so the backdrop may still land on top. Try again then.
	func isInFront() -> Bool {
		WindowInfo.onScreen().first { $0.layer == 0 && $0.frame.width > 100 }.map { $0.pid == pid && $0.title.hasPrefix(title) } == true
			&& NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
	}
	for _ in 0..<20 {
		AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
		await pause(0.15)
		if isInFront() { return }
	}
	throw Failure("\(title)… didn't come to the front.")
}

func onlyInstance(of bundleID: String) throws -> pid_t {
	let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
	guard let app = running.first, running.count == 1 else {
		throw Failure("Expected one running \(bundleID), found \(running.count).")
	}
	return app.processIdentifier
}

// MARK: - Picker

@MainActor
struct Picker {
	let pid: pid_t
	let layout: Layout

	init(layout: Layout) throws {
		pid = try onlyInstance(of: "com.franhrzenjak.pasteup")
		self.layout = layout
	}

	/// Pasteup's only floating window.
	var window: WindowInfo? {
		WindowInfo.onScreen().first { $0.pid == pid && $0.layer == Int(CGWindowLevelForKey(.floatingWindow)) }
	}

	func open() async throws {
		guard window == nil else {
			throw Failure("The picker is already open.")
		}
		await Input.press(kVK_ANSI_V, modifiers: [Input.control, Input.command])
		for _ in 0..<75 where window == nil {
			await pause(0.02)
		}
		guard let window else {
			throw Failure("The picker didn't open within 1.5 s.")
		}
		let expected = layout.picker
		guard abs(window.frame.minX - expected.minX) <= 1, abs(window.frame.minY - expected.minY) <= 1, window.frame.size == expected.size else {
			throw Failure("The picker opened at \(window.frame), expected \(expected).")
		}
	}

	/// Presses a key that acts on the picker. Without the picker, the key would go to the app behind it.
	func press(_ keyCode: Int) async throws {
		guard window != nil else {
			throw Failure("The picker isn't open.")
		}
		await Input.press(keyCode)
	}

	func waitUntilClosed() async throws {
		for _ in 0..<75 where window != nil {
			await pause(0.02)
		}
		guard window == nil else {
			throw Failure("The picker didn't close within 1.5 s.")
		}
	}
}

// MARK: - Table

/// Captures a window at 2× without the pointer.
func capture(_ window: WindowInfo) async throws -> CGImage {
	let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
	guard let scWindow = content.windows.first(where: { $0.windowID == window.id }) else {
		throw Failure("ScreenCaptureKit can't see the window \(window.title).")
	}
	let configuration = SCStreamConfiguration()
	configuration.width = Int(window.frame.width * 2)
	configuration.height = Int(window.frame.height * 2)
	configuration.showsCursor = false
	configuration.ignoreShadowsSingleWindow = true
	return try await SCScreenshotManager.captureImage(
		contentFilter: SCContentFilter(desktopIndependentWindow: scWindow),
		configuration: configuration
	)
}

/// Finds a table's header row, the only large area with the header fill: about 190, 192, 191 once the
/// Display P3 capture is drawn into an sRGB context (Numbers' gray is 201, 203, 202 in sRGB per NSColor).
/// Numbers doesn't expose table cells through Accessibility, so this reads the window's pixels.
/// Only long horizontal runs of the fill count, because antialiased text has pixels of the same gray in short runs,
/// and only where they cover most of the table's width, because Numbers marks the selected column with a similar gray.
/// The capture is saved in `folder`, to see what went wrong if this fails.
func findHeader(in window: WindowInfo, size expected: CGSize, savingTo folder: URL) async throws -> CGRect {
	let image = try await capture(window)
	try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: folder.appending(path: "table.png"))
	let width = image.width
	let height = image.height
	let context = CGContext(
		data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
		space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
	)!
	context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
	let pixels = context.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
	let scale = CGFloat(width) / window.frame.width
	let minimumRun = Int(16 * scale)

	func isHeaderFill(_ offset: Int) -> Bool {
		abs(Int(pixels[offset]) - 190) <= 8 && abs(Int(pixels[offset + 1]) - 192) <= 8 && abs(Int(pixels[offset + 2]) - 191) <= 8
			&& abs(Int(pixels[offset]) - Int(pixels[offset + 2])) <= 4
	}

	// Skip the title and tab bars at the top and the scroll bars at the edges.
	let edge = Int(24 * scale)
	var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
	for row in Int(60 * scale)..<(height - edge) {
		var runStart = -1
		var covered = 0
		var rowMinX = Int.max, rowMaxX = Int.min
		for column in edge...(width - edge) {
			let matches = column < width - edge && isHeaderFill((row * width + column) * 4)
			if matches, runStart < 0 {
				runStart = column
			} else if !matches, runStart >= 0 {
				if column - runStart >= minimumRun {
					covered += column - runStart
					rowMinX = min(rowMinX, runStart)
					rowMaxX = max(rowMaxX, column - 1)
				}
				runStart = -1
			}
		}
		if CGFloat(covered) >= expected.width * scale / 2 {
			minX = min(minX, rowMinX)
			maxX = max(maxX, rowMaxX)
			minY = min(minY, row)
			maxY = max(maxY, row)
		}
	}
	guard minX <= maxX else {
		throw Failure("No table header found in \(window.title).")
	}
	let header = CGRect(
		x: window.frame.minX + CGFloat(minX) / scale,
		y: window.frame.minY + CGFloat(minY) / scale,
		width: CGFloat(maxX - minX + 1) / scale,
		height: CGFloat(maxY - minY + 1) / scale
	)
	guard abs(header.width - expected.width) <= 4, abs(header.height - expected.height) <= 4 else {
		throw Failure("The table header in \(window.title) is \(header.size); expected \(expected).")
	}
	return header
}

// MARK: - Recording

/// Records an area of the main display to a movie file with ScreenCaptureKit, without the other apps' windows.
/// It excludes them instead of including only the demo apps, because then macOS would mark the windows as shared
/// and replace their red, yellow and green buttons.
final class Recorder: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
	private var stream: SCStream?
	private var started: CheckedContinuation<Void, Error>?
	private var finished: CheckedContinuation<Void, Error>?
	/// When the first frame was recorded, on the `CACurrentMediaTime` clock.
	private(set) var startTime: Double = 0

	func start(layout: Layout, region: CGRect, pids: [pid_t], to url: URL) async throws {
		let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
		guard let display = content.displays.first(where: { $0.displayID == layout.displayID }) else {
			throw Failure("ScreenCaptureKit can't see the main display.")
		}
		// Not another process of a demo app, like your own TextEdit: its windows are behind the backdrop anyway.
		let demoApps = Set(pids.compactMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier })
		let others = content.applications.filter { !pids.contains($0.processID) && !demoApps.contains($0.bundleIdentifier) }
		let configuration = SCStreamConfiguration()
		configuration.sourceRect = region.offsetBy(dx: -layout.display.minX, dy: -layout.display.minY)
		configuration.width = Int(region.width * 2)
		configuration.height = Int(region.height * 2)
		configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
		configuration.showsCursor = true
		configuration.queueDepth = 8
		let filter = SCContentFilter(display: display, excludingApplications: others, exceptingWindows: [])
		let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)

		try? FileManager.default.removeItem(at: url)
		let outputConfiguration = SCRecordingOutputConfiguration()
		outputConfiguration.outputURL = url
		outputConfiguration.outputFileType = .mov
		outputConfiguration.videoCodecType = .hevc
		try stream.addRecordingOutput(SCRecordingOutput(configuration: outputConfiguration, delegate: self))
		self.stream = stream

		try await withCheckedThrowingContinuation { continuation in
			started = continuation
			stream.startCapture { error in
				if let error {
					DispatchQueue.main.async { self.resumeStarted(throwing: error) }
				}
			}
		}
	}

	func stop() async throws {
		try await withCheckedThrowingContinuation { continuation in
			finished = continuation
			stream?.stopCapture { error in
				if let error {
					DispatchQueue.main.async { self.resumeFinished(throwing: error) }
				}
			}
		}
	}

	func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
		let time = CACurrentMediaTime()
		DispatchQueue.main.async {
			self.startTime = time
			self.resumeStarted(throwing: nil)
		}
	}

	func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
		DispatchQueue.main.async { self.resumeFinished(throwing: nil) }
	}

	func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
		DispatchQueue.main.async {
			self.resumeStarted(throwing: error)
			self.resumeFinished(throwing: error)
		}
	}

	private func resumeStarted(throwing error: Error?) {
		guard let started else { return }
		self.started = nil
		if let error { started.resume(throwing: error) } else { started.resume() }
	}

	private func resumeFinished(throwing error: Error?) {
		guard let finished else { return }
		self.finished = nil
		if let error { finished.resume(throwing: error) } else { finished.resume() }
	}
}

/// What the caption bar shows and when. Times are seconds since the first recorded frame.
struct Event: Codable {
	enum Kind: String, Codable {
		/// The first and the last moment of the scene; the recording has some margin around them.
		case start, end
		/// The caption changes to `caption`; the part in `dimmed`, before or after it, is shown in gray.
		case caption
		/// The keys shown in the bar change to `keys`. Each string is one key or shortcut.
		case keys
		/// The key or shortcut `pressed` lights up.
		case press
	}

	let time: Double
	let kind: Kind
	var caption: String?
	var dimmedBefore: String?
	var dimmedAfter: String?
	var keys: [String]?
	var pressed: String?
}

/// Runs a scene against the clock and logs its events. Scene times are seconds since the scene started.
@MainActor
final class Scene {
	private let recorder = Recorder()
	private var origin = 0.0
	private var events: [Event] = []
	private var worstDelay = 0.0
	private var region = CGRect.zero
	private var pids: [pid_t] = []

	/// Records `play` and writes raw.mov and events.json into the folder.
	func record(layout: Layout, region: CGRect, pids: [pid_t], into folder: URL, play: (Scene) async throws -> Void) async throws {
		self.region = region
		self.pids = pids
		try requireNoOtherWindows()
		try await recorder.start(layout: layout, region: region, pids: pids, to: folder.appending(path: "raw.mov"))
		origin = CACurrentMediaTime() + 0.5
		do {
			try await wait(until: 0)
			log(.start)
			try await play(self)
			log(.end)
			await pause(0.3)
			try requireNoOtherWindows()
		} catch {
			// The failure of the scene is the one to report.
			try? await recorder.stop()
			throw error
		}
		try await recorder.stop()

		guard worstDelay < 0.3 else {
			throw Failure(String(format: "The take ran up to %.2f s late, so its timing is off. Try again.", worstDelay))
		}
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		try encoder.encode(events).write(to: folder.appending(path: "events.json"))
		print(String(format: "record: %.1f s, at most %.2f s late", CACurrentMediaTime() - origin - 0.3, worstDelay))
	}

	/// A notification or another app's panel above the demo windows could be recorded, or take a click.
	private func requireNoOtherWindows() throws {
		let other = WindowInfo.onScreen().first {
			$0.layer > 0 && !pids.contains($0.pid) && !["Window Server", "Dock"].contains($0.owner) && $0.frame.intersects(region)
		}
		if let other {
			throw Failure("A window of \(other.owner) is in the recorded area.")
		}
	}

	func wait(until time: Double) async throws {
		try requireNoOtherWindows()
		let remaining = origin + time - CACurrentMediaTime()
		if remaining > 0 {
			await pause(remaining)
		} else {
			worstDelay = max(worstDelay, -remaining)
		}
	}

	func caption(_ text: String, dimmedBefore: String? = nil, dimmedAfter: String? = nil) {
		log(.caption) { $0.caption = text; $0.dimmedBefore = dimmedBefore; $0.dimmedAfter = dimmedAfter }
	}

	func keys(_ keys: [String]) {
		log(.keys) { $0.keys = keys }
	}

	func pressed(_ key: String) {
		log(.press) { $0.pressed = key }
	}

	private func log(_ kind: Event.Kind, _ fill: (inout Event) -> Void = { _ in }) {
		var event = Event(time: CACurrentMediaTime() - recorder.startTime, kind: kind)
		fill(&event)
		events.append(event)
	}
}

// MARK: - Backdrop

/// A plain light surface behind the demo windows, covering whatever else is on the display.
@MainActor
func showBackdrop() async throws -> NSWindow {
	guard let screen = NSScreen.screens.first else {
		throw Failure("No display is active.")
	}
	let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
	window.backgroundColor = NSColor(srgbRed: 0.875, green: 0.902, blue: 0.953, alpha: 1)
	window.isReleasedWhenClosed = false
	window.setFrame(screen.frame, display: true)
	window.orderFrontRegardless()
	await pause(0.5)
	return window
}

/// Makes this process frontmost, so no key press of a scene without other apps can reach yours.
@MainActor
func bringSelfToFront() async throws {
	NSApp.activate(ignoringOtherApps: true)
	for _ in 0..<50 where NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() {
		await pause(0.05)
	}
	try requireFrontmost(getpid())
}

// MARK: - Hero scene

/// The four values, in the order they're copied and pasted.
let copiedValues = ["Ada Lovelace", "ada@example.com", "+44 20 7946 0958", "221B Baker Street, London"]

@MainActor
func recordHero(into folder: URL, message: String, textEdit: pid_t) async throws {
	let layout = try Layout()
	let picker = try Picker(layout: layout)
	let numbers = try onlyInstance(of: "com.apple.iWork.Numbers")
	let backdrop = try await showBackdrop()
	defer { backdrop.orderOut(nil) }

	try await bringToFront(numbers, window: "Guest list")
	guard let sheet = WindowInfo.onScreen().first(where: { $0.pid == numbers && $0.layer == 0 && $0.title.hasPrefix("Guest list") }) else {
		throw Failure("The spreadsheet isn't on screen.")
	}
	try await bringToFront(textEdit, window: "Message from Ada")
	guard let note = Element(pid: textEdit).child(kAXFocusedWindowAttribute),
	      let text = note.first(where: { $0.string(kAXRoleAttribute) == kAXTextAreaRole })
	else {
		throw Failure("The message isn't open in TextEdit.")
	}
	try note.setFrame(layout.noteWindow)
	guard text.string(kAXValueAttribute) == message else {
		throw Failure("TextEdit shows a different text than the message file.")
	}
	// Put the caret behind the text, where it doesn't distract.
	var end = CFRange(location: (message as NSString).length, length: 0)
	try text.set(kAXSelectedTextRangeAttribute, to: AXValueCreate(.cfRange, &end)!)
	try await Input.move(to: layout.restPoint, duration: 0.3)
	await pause(1)

	guard note.frame == layout.noteWindow else {
		throw Failure("The message window is at \(String(describing: note.frame)), expected \(layout.noteWindow).")
	}
	try requireWindow(of: numbers, at: CGPoint(x: layout.sheetWindow.midX, y: layout.sheetWindow.maxY - 20))
	let header = try await findHeader(in: sheet, size: CGSize(width: 700, height: 32), savingTo: folder)
	guard header.minY >= layout.picker.maxY + 8 else {
		throw Failure("The picker would cover the table: the header starts at \(header.minY), the picker ends at \(layout.picker.maxY).")
	}
	// The second row below the header, in the first column. To the right of the text that will be pasted.
	let nameCell = CGPoint(x: header.minX + 122, y: header.minY + 2.5 * header.height + 3)
	let selections = try copiedValues.map { value in
		let range = (message as NSString).range(of: value)
		guard range.location != NSNotFound else {
			throw Failure("\(value) isn't in the message.")
		}
		return try text.bounds(of: range)
	}

	try await Scene().record(layout: layout, region: layout.heroRegion, pids: [textEdit, numbers, picker.pid, getpid()], into: folder) { scene in
		scene.caption("Copy several things,", dimmedAfter: "then paste them in order.")
		scene.keys(["⌘C"])

		// Each copy: drag across the text, look at it for a moment, copy.
		for (value, (bounds, copyTime)) in zip(copiedValues, zip(selections, [2.05, 3.7, 5.35, 7.0])) {
			try await scene.wait(until: copyTime - 1.4)
			try requireFrontmost(textEdit)
			try await Input.move(to: CGPoint(x: bounds.minX + 0.5, y: bounds.midY), duration: 0.38)
			try await scene.wait(until: copyTime - 0.95)
			try requireWindow(of: textEdit, at: Input.pointer)
			try Input.mouseDown()
			await Input.drag(to: CGPoint(x: bounds.maxX + 0.5, y: bounds.midY), duration: 0.45)
			Input.mouseUp()
			try await scene.wait(until: copyTime)
			guard text.string(kAXSelectedTextAttribute) == value else {
				throw Failure("Selected \(text.string(kAXSelectedTextAttribute) ?? "nothing") instead of \(value).")
			}
			try requireFrontmost(textEdit)
			scene.pressed("⌘C")
			await Input.press(kVK_ANSI_C, modifiers: [Input.command])
		}

		// Pasteup checks the clipboard every 0.3 to 0.4 s and notes the frontmost app, so stay a moment.
		try await scene.wait(until: 7.45)
		try await Input.move(to: nameCell, duration: 0.42)
		try await scene.wait(until: 7.95)
		try requireWindow(of: numbers, at: Input.pointer)
		try await Input.click()
		scene.caption("then paste them in order.", dimmedBefore: "Copy several things,")
		scene.keys(["⌃⌘V", "↓", "↩", "⇥"])
		try await scene.wait(until: 8.1)
		try await Input.move(to: layout.restPoint, duration: 0.33)

		let pastes: [(open: Double, paste: Double)] = [(8.45, 10.4), (11.3, 12.7), (13.55, 14.45), (15.3, 16.1)]
		for (index, times) in pastes.enumerated() {
			if index > 0 {
				try await scene.wait(until: pastes[index - 1].paste + 0.5)
				try requireFrontmost(numbers)
				scene.pressed("⇥")
				await Input.press(kVK_Tab)
			}
			if index == 1 {
				try await scene.wait(until: times.open - 0.3)
				scene.keys(["⌃⌘V", "↩", "⇥"])
			}
			try await scene.wait(until: times.open)
			try requireFrontmost(numbers)
			switch index {
			case 0: scene.caption("First paste: go down to your first copy.")
			case 1: scene.caption("Pasteup highlights the next clip by itself.")
			case 2: scene.caption("Every next clip is just ⌃⌘V, ↩.")
			default: break
			}
			scene.pressed("⌃⌘V")
			try await picker.open()
			if index == 0 {
				for time in [9.35, 9.6, 9.85] {
					try await scene.wait(until: time)
					scene.pressed("↓")
					try await picker.press(kVK_DownArrow)
				}
			}
			try await scene.wait(until: times.paste)
			try requireFrontmost(numbers)
			scene.pressed("↩")
			try await picker.press(kVK_Return)
			try await picker.waitUntilClosed()
		}
		try await scene.wait(until: 16.5)
		scene.caption("Copied in order, pasted in order.")
		try await scene.wait(until: 18.6)
		try requireFrontmost(numbers)
	}
}

// MARK: - Arrange scene

@MainActor
func recordArrange(into folder: URL) async throws {
	let layout = try Layout()
	let picker = try Picker(layout: layout)
	let backdrop = try await showBackdrop()
	defer { backdrop.orderOut(nil) }
	try await bringSelfToFront()
	try await Input.move(to: CGPoint(x: layout.picker.maxX + 90, y: layout.picker.maxY - 70), duration: 0.3)
	try await picker.open()
	await pause(0.6)

	func grabPoint(row: Int) -> CGPoint {
		CGPoint(x: layout.picker.minX + 300, y: layout.pickerRow(row).midY)
	}

	try await Scene().record(layout: layout, region: layout.arrangeRegion, pids: [picker.pid, getpid()], into: folder) { scene in
		scene.keys([])
		scene.caption("Copied in the wrong order? Drag it into place.")
		try await scene.wait(until: 0.7)
		try await Input.move(to: grabPoint(row: 0), duration: 0.6)
		try await scene.wait(until: 1.5)
		try Input.mouseDown()
		// Between the middles of the 4th and the 5th row, so the clip lands between them.
		await Input.drag(to: CGPoint(x: grabPoint(row: 0).x, y: layout.pickerRow(3).maxY + 2), duration: 1.3)
		try await scene.wait(until: 3.4)
		Input.mouseUp()

		try await scene.wait(until: 4.3)
		scene.caption("Don't need it? Drag it out to delete it.")
		try await Input.move(to: grabPoint(row: 4), duration: 0.5)
		try await scene.wait(until: 5.1)
		try Input.mouseDown()
		await Input.drag(to: CGPoint(x: layout.picker.maxX + 15, y: grabPoint(row: 4).y + 14), duration: 1.2)
		try await scene.wait(until: 7.5)
		Input.mouseUp()
		try await scene.wait(until: 9.2)
	}
	try await picker.press(kVK_Escape)
	try await picker.waitUntilClosed()
}

// MARK: - Screenshots

/// Captures a window with its shadow at full resolution.
func screenshot(_ window: WindowInfo, to url: URL) throws {
	try? FileManager.default.removeItem(at: url)
	let process = Process()
	process.executableURL = URL(filePath: "/usr/sbin/screencapture")
	process.arguments = ["-x", "-l\(window.id)", url.path]
	try process.run()
	process.waitUntilExit()
	guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
		throw Failure("Capturing \(url.lastPathComponent) failed.")
	}
}

@MainActor
func captureStills(into folder: URL) async throws {
	let layout = try Layout()
	let picker = try Picker(layout: layout)
	let backdrop = try await showBackdrop()
	defer { backdrop.orderOut(nil) }
	try await bringSelfToFront()
	try await Input.move(to: layout.restPoint, duration: 0.3)

	func capturePicker(as name: String) async throws {
		await pause(0.8)
		guard let window = picker.window else {
			throw Failure("The picker isn't open.")
		}
		try screenshot(window, to: folder.appending(path: name))
	}

	try await picker.open()
	try await capturePicker(as: "picker.png")
	try await picker.press(kVK_RightArrow)
	try await capturePicker(as: "saved.png")
	try await picker.press(kVK_Escape)
	try await picker.waitUntilClosed()

	// Settings, from the menu of Pasteup's menu bar icon. Pressed through Accessibility, because where the icon is
	// (and whether it's visible) depends on the other icons.
	let app = Element(pid: picker.pid)
	guard let command = app.child("AXExtrasMenuBar")?.first(where: { $0.string(kAXTitleAttribute) == "Settings…" }) else {
		throw Failure("Pasteup's menu has no Settings… command.")
	}
	AXUIElementPerformAction(command.element, kAXPressAction as CFString)

	func settingsWindow() -> WindowInfo? {
		WindowInfo.onScreen().first { $0.pid == picker.pid && $0.layer == 0 && $0.title == "Pasteup Settings" }
	}
	for _ in 0..<60 where settingsWindow() == nil {
		await pause(0.05)
	}
	guard let window = settingsWindow() else {
		throw Failure("The settings window didn't open.")
	}
	try await bringToFront(picker.pid, window: "Pasteup Settings")
	await pause(0.5)
	guard app.first(where: { [$0.string(kAXValueAttribute), $0.string(kAXDescriptionAttribute)].contains("Granted") }) != nil else {
		throw Failure("Pasteup doesn't have the Accessibility permission, which the screenshot should show.")
	}
	// The history size field gets the focus when the window opens and its content is selected. Put the caret
	// behind it instead.
	await Input.press(kVK_RightArrow)
	await pause(0.5)
	try screenshot(window, to: folder.appending(path: "settings.png"))
}

// MARK: - Main

@MainActor
func check() async throws {
	let session = CGSessionCopyCurrentDictionary() as? [String: Any]
	guard session?["CGSSessionScreenIsLocked"] as? Bool != true, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else {
		throw Failure("The Mac is locked or its display is asleep.")
	}
	let layout = try Layout()
	var missing: [String] = []
	if !CGPreflightScreenCaptureAccess() { missing.append("Screen Recording") }
	if !AXIsProcessTrusted() || !CGPreflightPostEventAccess() { missing.append("Accessibility") }
	guard missing.isEmpty else {
		throw Failure("The app that runs this script needs \(missing.joined(separator: " and ")) (System Settings → Privacy & Security).")
	}
	// macOS asks now and then whether an app may keep recording the screen. Better here than in the middle of a take.
	guard let display = try await SCShareableContent.current.displays.first(where: { $0.displayID == layout.displayID }) else {
		throw Failure("ScreenCaptureKit can't see the main display.")
	}
	let configuration = SCStreamConfiguration()
	configuration.width = 64
	configuration.height = 40
	_ = try await SCScreenshotManager.captureImage(
		contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration
	)
}

func run(_ scene: @escaping @MainActor () async throws -> Void) -> Never {
	let app = NSApplication.shared
	app.setActivationPolicy(.accessory)
	// take.sh stops an interrupted scene with SIGTERM, maybe in the middle of a drag.
	let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
		signal(number, SIG_IGN)
		let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
		source.setEventHandler {
			MainActor.assumeIsolated { Input.release() }
			exit(128 + number)
		}
		source.resume()
		return source
	}
	Task { @MainActor in
		do {
			try await scene()
			exit(0)
		} catch {
			Input.release()
			FileHandle.standardError.write(Data("record: \(error)\n".utf8))
			exit(1)
		}
	}
	withExtendedLifetime(signals) { app.run() }
	exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
	switch (arguments.first, arguments.count) {
	case ("check", 1):
		run { try await check() }
	case ("release", 1):
		MainActor.assumeIsolated { Input.release() }
	case ("layout", 1):
		let layout = try Layout()
		print([layout.sheetWindow, layout.buildWindow].flatMap { [$0.minX, $0.minY, $0.maxX, $0.maxY].map { String(Int($0)) } }.joined(separator: " "))
	case ("hero", 4):
		let message = try String(contentsOf: URL(filePath: arguments[2]), encoding: .utf8)
		guard let textEdit = pid_t(arguments[3]) else {
			throw Failure("\(arguments[3]) isn't a process ID.")
		}
		run { try await recordHero(into: URL(filePath: arguments[1], directoryHint: .isDirectory), message: message, textEdit: textEdit) }
	case ("arrange", 2):
		run { try await recordArrange(into: URL(filePath: arguments[1], directoryHint: .isDirectory)) }
	case ("stills", 2):
		run { try await captureStills(into: URL(filePath: arguments[1], directoryHint: .isDirectory)) }
	default:
		throw Failure("usage: record check | release | layout | hero <folder> <message.txt> <TextEdit pid> | arrange <folder> | stills <folder>")
	}
} catch {
	FileHandle.standardError.write(Data("record: \(error)\n".utf8))
	exit(1)
}
