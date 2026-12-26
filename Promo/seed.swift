// Fills the demo home folder with clips for one promo scene, using Pasteup's own storage code, and puts the
// newest clip on the clipboard, so the demo Pasteup finds nothing new to record when it starts.
//
//   CFFIXED_USER_HOME=<demo home> seed <hero|arrange|stills> <demo home>
//       It deletes the clips in that home folder first, so it refuses to run on any other one.
//   seed hash
//       Prints Pasteup's hash of the clipboard, or nothing if Pasteup would ignore the content.
import AppKit
import PasteupCore

struct Failure: Error, CustomStringConvertible {
	let description: String
}

/// A demo clip: what's copied, from which app, and how long ago.
struct Seed {
	enum Content {
		case text(String)
		case color(NSColor)
	}

	let content: Content
	let app: SourceApp
	let age: TimeInterval

	func write(to pasteboard: NSPasteboard) {
		pasteboard.clearContents()
		switch content {
		case .text(let text): pasteboard.setString(text, forType: .string)
		case .color(let color): pasteboard.writeObjects([color])
		}
	}

	/// Captured the way Pasteup does it, then given its demo source and age.
	func captured(from pasteboard: NSPasteboard) throws -> CapturedClip {
		write(to: pasteboard)
		guard var captured = PasteboardCodec.capture(from: pasteboard, date: Date(timeIntervalSinceNow: -age)) else {
			throw Failure(description: "Pasteup can't read the demo clip \(content).")
		}
		captured.clip.sourceApp = app
		return captured
	}
}

@main
enum SeedTool {
	static let textEdit = SourceApp(bundleID: "com.apple.TextEdit", name: "TextEdit")
	static let safari = SourceApp(bundleID: "com.apple.Safari", name: "Safari")
	static let messages = SourceApp(bundleID: "com.apple.MobileSMS", name: "Messages")
	static let mail = SourceApp(bundleID: "com.apple.mail", name: "Mail")
	static let maps = SourceApp(bundleID: "com.apple.Maps", name: "Maps")
	static let colorMeter = SourceApp(bundleID: "com.apple.DigitalColorMeter", name: "Digital Color Meter")

	static let link = "https://status.example.com/incidents/4821"

	/// Copied before the demo starts. Together with the four values, the list is exactly full without scrolling.
	static let older = [
		Seed(content: .text("Standup moved to 9:30 tomorrow"), app: messages, age: 7300),
		Seed(content: .color(NSColor(srgbRed: 0.27, green: 0.37, blue: 0.90, alpha: 1)), app: colorMeter, age: 10900),
		Seed(content: .text(link), app: safari, age: 18100),
	]
	static let saved = [
		Seed(content: .text("Thanks for your message! I'll get back to you by tomorrow."), app: mail, age: 86400 * 3),
		Seed(content: .text("Community Hall, 12 Example Street, London"), app: maps, age: 86400 * 5),
		Seed(content: .text(link), app: safari, age: 18100),
	]

	static func value(_ text: String, age: TimeInterval) -> Seed {
		Seed(content: .text(text), app: textEdit, age: age)
	}

	static func main() {
		do {
			try run()
		} catch {
			FileHandle.standardError.write(Data("seed: \(error)\n".utf8))
			exit(1)
		}
	}

	static func run() throws {
		let arguments = CommandLine.arguments
		if arguments.dropFirst() == ["hash"] {
			if let captured = PasteboardCodec.capture(from: .general, date: .now) { print(captured.clip.contentHash) }
			return
		}
		guard arguments.count == 3 else {
			throw Failure(description: "usage: seed <hero|arrange|stills> <demo home> | seed hash")
		}
		let home = URL(filePath: arguments[2], directoryHint: .isDirectory).standardizedFileURL
		let folder = ClipStore.historyDirectory.standardizedFileURL
		guard home.path.hasSuffix("/build/promo/home"), folder.path.hasPrefix(home.path + "/") else {
			throw Failure(description: "Refusing to touch \(folder.path): it isn't in a build/promo/home folder.")
		}

		let history: [Seed]
		var stickyRow = 0
		switch arguments[1] {
		case "hero":
			history = older
		case "arrange":
			// The name was copied last, although it should be pasted first.
			history = [
				value("Ada Lovelace", age: 62), value("221B Baker Street, London", age: 66),
				value("+44 20 7946 0958", age: 69), value("ada@example.com", age: 73),
			] + older
		case "stills":
			// After two pastes: the name and the email address are on top, the phone number is next.
			history = [
				value("ada@example.com", age: 73), value("Ada Lovelace", age: 76),
				value("221B Baker Street, London", age: 66), value("+44 20 7946 0958", age: 69),
			] + older
			stickyRow = 3
		default:
			throw Failure(description: "unknown scene \(arguments[1])")
		}

		if FileManager.default.fileExists(atPath: folder.path) {
			try FileManager.default.removeItem(at: folder)
		}
		let historyStore = ClipStore(directory: ClipStore.historyDirectory, indexName: "history.json")
		let savedStore = ClipStore(directory: ClipStore.savedDirectory, indexName: "saved.json")
		let historyClips = try store(history, in: historyStore)
		try historyStore.saveIndex(ClipIndex(history: ClipHistory(clips: historyClips, stickyRow: stickyRow)))
		let savedClips = try store(saved, in: savedStore)
		try savedStore.saveIndex(ClipIndex(saved: SavedClips(clips: savedClips)))

		history[0].write(to: .general)
		guard PasteboardCodec.capture(from: .general, date: .now)?.clip.contentHash == historyClips[0].contentHash else {
			throw Failure(description: "The clipboard doesn't match the newest demo clip.")
		}
		// The pasteboard server may still be reading the data when the process exits.
		Thread.sleep(forTimeInterval: 0.5)
	}

	static func store(_ seeds: [Seed], in store: ClipStore) throws -> [Clip] {
		try store.prepare()
		let pasteboard = NSPasteboard.withUniqueName()
		defer { pasteboard.releaseGlobally() }
		return try seeds.map { seed in
			let captured = try seed.captured(from: pasteboard)
			try store.writeBlobs(of: captured.clip, items: captured.items, thumbnail: captured.thumbnailPNG)
			return captured.clip
		}
	}
}
