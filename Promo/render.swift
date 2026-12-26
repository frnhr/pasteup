// Renders what surrounds the promo recordings. Nothing is drawn on top of them.
//
//   render bar <events.json> <width in points> <width in pixels> <output.mov>
//       The bar below the recording, 88 pt high: the caption on the left and the keys on the right. A key or
//       shortcut lights up when it's pressed. The movie runs from the scene's start to its end event, at 60 fps.
//   render card <icon.png> <appstore|web> <seconds> <output.mov>
//       The end card of the videos, 1920 × 1080 at 60 fps.
import AppKit
import AVFoundation

struct Failure: Error, CustomStringConvertible {
	let description: String
}

// MARK: - Drawing helpers

func clamp(_ value: Double) -> Double {
	min(1, max(0, value))
}

func easeOut(_ progress: Double) -> Double {
	1 - pow(1 - clamp(progress), 3)
}

func easeInOut(_ progress: Double) -> Double {
	let progress = clamp(progress)
	return progress < 0.5 ? 4 * pow(progress, 3) : 1 - pow(-2 * progress + 2, 3) / 2
}

func gray(_ white: CGFloat, blue: CGFloat? = nil) -> NSColor {
	NSColor(srgbRed: white, green: white, blue: blue ?? white, alpha: 1)
}

func attributed(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
	NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
}

// MARK: - Writing

/// Writes a movie frame by frame. `draw` gets a context in points with the origin at the top left.
func writeMovie(to url: URL, points: CGSize, pixels: CGSize, duration: Double, draw: (Double, CGContext) -> Void) throws {
	try? FileManager.default.removeItem(at: url)
	let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
	let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
		AVVideoCodecKey: AVVideoCodecType.proRes4444,
		AVVideoWidthKey: Int(pixels.width),
		AVVideoHeightKey: Int(pixels.height),
	])
	input.expectsMediaDataInRealTime = false
	let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
		kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
		kCVPixelBufferWidthKey as String: Int(pixels.width),
		kCVPixelBufferHeightKey as String: Int(pixels.height),
	])
	writer.add(input)
	func writerError() -> Failure {
		Failure(description: "Writing \(url.path) failed: \(writer.error.map(String.init(describing:)) ?? "unknown error")")
	}
	guard writer.startWriting() else { throw writerError() }
	writer.startSession(atSourceTime: .zero)

	for frame in 0..<Int((duration * 60).rounded(.up)) {
		while !input.isReadyForMoreMediaData {
			Thread.sleep(forTimeInterval: 0.002)
		}
		var pixelBuffer: CVPixelBuffer?
		CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
		guard let pixelBuffer else { throw writerError() }
		CVPixelBufferLockBaseAddress(pixelBuffer, [])
		let context = CGContext(
			data: CVPixelBufferGetBaseAddress(pixelBuffer),
			width: Int(pixels.width),
			height: Int(pixels.height),
			bitsPerComponent: 8,
			bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
			space: CGColorSpace(name: CGColorSpace.sRGB)!,
			bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
		)!
		context.translateBy(x: 0, y: pixels.height)
		context.scaleBy(x: pixels.width / points.width, y: -pixels.height / points.height)
		NSGraphicsContext.saveGraphicsState()
		NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
		draw(Double(frame) / 60, context)
		NSGraphicsContext.restoreGraphicsState()
		CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
		guard adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 60)) else {
			throw writerError()
		}
	}
	input.markAsFinished()
	let finished = DispatchSemaphore(value: 0)
	writer.finishWriting { finished.signal() }
	finished.wait()
	guard writer.status == .completed else { throw writerError() }
}

// MARK: - Caption bar

/// See record.swift, which writes these.
struct Event: Decodable {
	enum Kind: String, Decodable {
		case start, end, caption, keys, press
	}

	let time: Double
	let kind: Kind
	let caption: String?
	let dimmedBefore: String?
	let dimmedAfter: String?
	let keys: [String]?
	let pressed: String?
}

/// The movie clock starts at the scene's start event.
struct Bar {
	static let height: CGFloat = 88
	static let margin: CGFloat = 20
	static let capHeight: CGFloat = 46
	static let capGap: CGFloat = 4
	static let groupGap: CGFloat = 14
	/// How long a pressed key stays lit.
	static let litTime = 0.45
	/// How long the keys take to make room when they change.
	static let changeTime = 0.25

	let width: CGFloat
	let duration: Double
	private let captions: [Event]
	private let keySets: [(time: Double, keys: [String])]
	private let presses: [(time: Double, key: String)]

	init(events: [Event], width: CGFloat) throws {
		guard let start = events.first(where: { $0.kind == .start })?.time, let end = events.last(where: { $0.kind == .end })?.time, end > start else {
			throw Failure(description: "events.json has no start and end.")
		}
		self.width = width
		duration = end - start
		captions = events.filter { $0.kind == .caption }.map {
			Event(time: $0.time - start, kind: .caption, caption: $0.caption, dimmedBefore: $0.dimmedBefore, dimmedAfter: $0.dimmedAfter, keys: nil, pressed: nil)
		}
		keySets = events.compactMap { event in event.keys.map { (event.time - start, $0) } }
		presses = events.compactMap { event in event.pressed.map { (event.time - start, $0) } }
		for press in presses {
			guard keySets.last(where: { $0.time <= press.time })?.keys.contains(press.key) == true else {
				throw Failure(description: "\(press.key) is pressed at \(press.time) s, but the bar doesn't show it then.")
			}
		}
		for (index, caption) in captions.enumerated() {
			let next = index + 1 < captions.count ? captions[index + 1].time : duration
			let room = width - 2 * Self.margin - Self.groupGap
			// Every set of keys that's shown while the caption is.
			let shown = keySets.enumerated().filter { setIndex, set in
				set.time < next && (setIndex + 1 == keySets.count || keySets[setIndex + 1].time > caption.time)
			}
			let keysWidth = shown.map { layout($0.element.keys).width }.max() ?? 0
			let captionWidth = text(of: caption).size().width
			guard captionWidth + keysWidth <= room else {
				throw Failure(description: "\"\(caption.caption ?? "")\" is \(Int(captionWidth + keysWidth - room)) pt too wide next to the keys.")
			}
		}
	}

	private func text(of caption: Event) -> NSAttributedString {
		let text = NSMutableAttributedString()
		func append(_ part: String?, color: NSColor) {
			guard let part, !part.isEmpty else { return }
			text.append(attributed(text.length > 0 ? " " + part : part, size: 20, weight: .semibold, color: color))
		}
		append(caption.dimmedBefore, color: gray(0.47, blue: 0.49))
		append(caption.caption, color: .white)
		append(caption.dimmedAfter, color: gray(0.47, blue: 0.49))
		return text
	}

	private static func capWidth(_ key: Character) -> CGFloat {
		44
	}

	private static func groupWidth(_ keys: String) -> CGFloat {
		keys.reduce(-capGap) { $0 + capWidth($1) + capGap }
	}

	/// The left edge of each group of keys, aligned to the right end of the bar, and the width of all.
	private func layout(_ keys: [String]) -> (positions: [String: CGFloat], width: CGFloat) {
		var positions: [String: CGFloat] = [:]
		var x = width - Self.margin
		for group in keys.reversed() {
			x -= Self.groupWidth(group)
			positions[group] = x
			x -= Self.groupGap
		}
		return (positions, keys.isEmpty ? 0 : width - Self.margin - x - Self.groupGap)
	}

	func draw(at time: Double, in context: CGContext) {
		context.setFillColor(gray(0.11, blue: 0.118).cgColor)
		context.fill(CGRect(x: 0, y: 0, width: width, height: Self.height))
		// An event logged with the first one, a moment after the start, already counts for the first frame.
		let time = time + 1.0 / 60
		if let caption = captions.last(where: { $0.time <= time }) {
			let text = text(of: caption)
			text.draw(at: CGPoint(x: Self.margin, y: (Self.height - text.size().height) / 2))
		}

		guard let current = keySets.lastIndex(where: { $0.time <= time }) else { return }
		let target = layout(keySets[current].keys).positions
		let previous = current > 0 ? layout(keySets[current - 1].keys).positions : target
		let change = easeInOut((time - keySets[current].time) / Self.changeTime)
		for (group, x) in previous where target[group] == nil && change < 1 {
			// Gone before the new keys appear, which may be in the same place.
			drawGroup(group, x: x, alpha: clamp(1 - 2 * change), time: time, in: context)
		}
		for (group, x) in target {
			let start = previous[group]
			drawGroup(group, x: (start ?? x) + (x - (start ?? x)) * change, alpha: start == nil ? clamp(2 * change - 1) : 1, time: time, in: context)
		}
	}

	private func drawGroup(_ group: String, x: CGFloat, alpha: Double, time: Double, in context: CGContext) {
		let pressed = presses.last { $0.key == group && $0.time <= time && time < $0.time + Self.litTime }
		let groupWidth = Self.groupWidth(group)
		context.saveGState()
		context.setAlpha(alpha)
		context.translateBy(x: x + groupWidth / 2, y: Self.height / 2)
		if let pressed {
			let scale = 1 + 0.12 * (1 - easeOut((time - pressed.time) / 0.25))
			context.scaleBy(x: scale, y: scale)
		}
		var left = -groupWidth / 2
		for key in group {
			let cap = CGRect(x: left, y: -Self.capHeight / 2, width: Self.capWidth(key), height: Self.capHeight)
			let path = CGPath(roundedRect: cap, cornerWidth: 9, cornerHeight: 9, transform: nil)
			context.addPath(path)
			if pressed != nil {
				context.setFillColor(NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1).cgColor)
				context.fillPath()
			} else {
				// A darker lower edge, like the side of a key.
				context.setFillColor(gray(0.15, blue: 0.16).cgColor)
				context.fillPath()
				context.addPath(CGPath(roundedRect: cap.insetBy(dx: 0, dy: 1.5).offsetBy(dx: 0, dy: -1.5), cornerWidth: 9, cornerHeight: 9, transform: nil))
				context.setFillColor(gray(0.235, blue: 0.25).cgColor)
				context.fillPath()
			}
			let label = attributed(String(key), size: 23, weight: .semibold, color: pressed != nil ? gray(0.07) : gray(0.8, blue: 0.82))
			let labelSize = label.size()
			label.draw(at: CGPoint(x: cap.midX - labelSize.width / 2, y: -labelSize.height / 2 - (pressed != nil ? 0 : 1)))
			left += cap.width + Self.capGap
		}
		context.restoreGState()
	}
}

// MARK: - End card

func drawEndCard(icon: NSImage, isWeb: Bool, time: Double, in context: CGContext) {
	let size = CGSize(width: 1920, height: 1080)
	let gradient = CGGradient(
		colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
		colors: [
			NSColor(srgbRed: 0.95, green: 0.96, blue: 0.99, alpha: 1).cgColor,
			NSColor(srgbRed: 0.83, green: 0.87, blue: 0.97, alpha: 1).cgColor,
		] as CFArray,
		locations: [0, 1]
	)!
	context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])

	let iconSize = 260 * (0.94 + 0.06 * easeOut(time / 0.6))
	let iconFrame = CGRect(x: (size.width - iconSize) / 2, y: 380 - iconSize / 2, width: iconSize, height: iconSize)
	icon.draw(in: iconFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)

	func line(_ text: NSAttributedString, y: CGFloat, delay: Double) {
		let textSize = text.size()
		context.saveGState()
		context.setAlpha(easeOut((time - delay) / 0.4))
		text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: y - textSize.height / 2))
		context.restoreGState()
	}
	line(attributed("Pasteup", size: 92, weight: .bold, color: gray(0.11)), y: 640, delay: 0.15)
	line(attributed("Copy in order. Paste in order.", size: 44, weight: .medium, color: gray(0.23)), y: 728, delay: 0.35)
	if isWeb {
		line(attributed("Free and open source · github.com/frnhr/pasteup", size: 30, weight: .regular, color: gray(0.43)), y: 812, delay: 0.55)
	}
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
do {
	switch (arguments.first, arguments.count) {
	case ("bar", 5):
		guard let points = Double(arguments[2]), let pixels = Double(arguments[3]) else {
			throw Failure(description: "The widths must be numbers.")
		}
		let events = try JSONDecoder().decode([Event].self, from: Data(contentsOf: URL(filePath: arguments[1])))
		let bar = try Bar(events: events, width: points)
		let size = CGSize(width: points, height: Bar.height)
		let pixelSize = CGSize(width: pixels, height: Bar.height * pixels / points)
		try writeMovie(to: URL(filePath: arguments[4]), points: size, pixels: pixelSize, duration: bar.duration) { bar.draw(at: $0, in: $1) }
		// For compose.sh, which cuts the recording to the same length.
		print(String(format: "%.3f %.3f", events.first { $0.kind == .start }!.time, bar.duration))
	case ("card", 5):
		guard let icon = NSImage(contentsOfFile: arguments[1]) else {
			throw Failure(description: "Can't read the icon at \(arguments[1]).")
		}
		guard ["appstore", "web"].contains(arguments[2]), let duration = Double(arguments[3]) else {
			throw Failure(description: "usage: render card <icon.png> <appstore|web> <seconds> <output.mov>")
		}
		let size = CGSize(width: 1920, height: 1080)
		try writeMovie(to: URL(filePath: arguments[4]), points: size, pixels: size, duration: duration) {
			drawEndCard(icon: icon, isWeb: arguments[2] == "web", time: $0, in: $1)
		}
	default:
		throw Failure(description: "usage: render bar <events.json> <width in points> <width in pixels> <output.mov> | render card <icon.png> <appstore|web> <seconds> <output.mov>")
	}
} catch {
	FileHandle.standardError.write(Data("render: \(error)\n".utf8))
	exit(1)
}
