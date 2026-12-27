// Compiled with the production AppController and its dependencies by Scripts/test-clipboard.sh.
// Only the alerts, the Accessibility check and the general pasteboard are stand-ins. No window opens, and your
// clipboard, clips and preferences aren't touched.
import AppKit
import KeyboardShortcuts
import PasteupCore

/// Records the errors instead of showing them.
enum Alerts {
	static var errors: [String] = []
	static var onError: () -> Void = {}

	static func showError(_ message: String, error: Error) {
		errors.append(message)
		onError()
	}
	static func confirm(title: String, message: String, confirmTitle: String) -> Bool { true }
	static func showAccessibilityNeeded() {}
}

/// Shadows the system function, so starting the controller doesn't ask for the permission.
func AXIsProcessTrusted() -> Bool { true }

extension NSPasteboard {
	private static let standIn = NSPasteboard.withUniqueName()

	@objc private class func standInForGeneral() -> NSPasteboard { standIn }

	static func replaceGeneral() {
		method_exchangeImplementations(
			class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general))!,
			class_getClassMethod(NSPasteboard.self, #selector(standInForGeneral))!
		)
		precondition(NSPasteboard.general.name == standIn.name)
	}

	func copy(_ text: String) {
		clearContents()
		setString(text, forType: .string)
	}
}

@main
enum ClipboardChecks {
	typealias Removal = (name: String, remove: (AppController, Int) -> Void)

	static let historyRemovals: [Removal] = [
		("⌘⌫ in History", { $0.delete(clipAt: $1, in: .history) }),
		("drag out of History", { $0.delete($0.history.clips[$1].id, in: .history) }),
	]
	/// ⌘S and the bookmark button share a function.
	static let savedRemovals: [Removal] = [
		("⌘⌫ in Saved", { $0.delete(clipAt: $1, in: .saved) }),
		("drag out of Saved", { $0.delete($0.saved.clips[$1].id, in: .saved) }),
		("unsave in Saved", { $0.toggleSaved(clipAt: $1, in: .saved) }),
		("unsave in History", { controller, row in
			let hash = controller.saved.clips[row].contentHash
			controller.toggleSaved(clipAt: controller.history.clips.firstIndex { $0.contentHash == hash }!, in: .history)
		}),
	]
	static let fileManager = FileManager.default
	static let historyStore = ClipStore(directory: ClipStore.historyDirectory, indexName: "history.json")
	static let savedStore = ClipStore(directory: ClipStore.savedDirectory, indexName: "saved.json")
	static let history = ["other", "delta", "alpha", "bravo", "charlie"]
	static let saved = ["alpha", "bravo", "charlie"]
	static var failures = 0
	static var changeCountAtStart = 0

	static func main() throws {
		// The checks delete the clips in the home folder, so they must never run on the real one.
		let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? ""
		guard home.hasSuffix("/.tmp/clipboard-checks-home"), ClipStore.historyDirectory.path.hasPrefix(home + "/") else {
			fatalError("Run Scripts/test-clipboard.sh instead. This isn't a disposable folder: \(ClipStore.historyDirectory.path)")
		}
		NSPasteboard.replaceGeneral()
		// No global hotkey. A registered default isn't stored.
		UserDefaults.standard.register(defaults: ["KeyboardShortcuts_showPicker": false])
		defer { NSPasteboard.general.releaseGlobally() }

		try checkHistory()
		try checkSaved()

		guard failures == 0 else {
			print("\(failures) clipboard checks failed")
			exit(1)
		}
		print("Clipboard checks passed")
	}

	static func checkHistory() throws {
		for (name, remove) in historyRemovals {
			var controller = try start()
			remove(controller, 0)
			expect(controller, "\(name), first clip", history: ["delta", "alpha", "bravo", "charlie"], written: true)

			controller = try start()
			remove(controller, 1)
			expect(controller, "\(name), second clip", history: ["other", "alpha", "bravo", "charlie"])

			controller = try start(history: ["other"])
			remove(controller, 0)
			expect(controller, "\(name), only clip", history: [], written: true)

			controller = try start()
			let unreadable = blobsFolder(of: historyStore).appending(path: controller.history.clips[1].id.uuidString)
			let setAside = ClipStore.historyDirectory.appending(path: "set-aside")
			try fileManager.moveItem(at: unreadable, to: setAside)
			remove(controller, 0)
			try fileManager.moveItem(at: setAside, to: unreadable)
			expect(controller, "\(name), unreadable new first clip", errors: 1)

			controller = try start()
			try withUnwritableIndex(of: historyStore) { remove(controller, 0) }
			expect(controller, "\(name), unwritable index", errors: 1)
		}

		var controller = try start()
		controller.move(controller.history.clips[2].id, before: controller.history.clips[0].id, in: .history)
		expect(controller, "move to the top of History", history: ["alpha", "other", "delta", "bravo", "charlie"], written: true)

		controller = try start()
		controller.move(controller.history.clips[2].id, before: controller.history.clips[1].id, in: .history)
		expect(controller, "move below the top of History", history: ["other", "alpha", "delta", "bravo", "charlie"])

		controller = try start()
		controller.confirmClearHistory()
		expect(controller, "clear the history", history: [], written: true)

		controller = try start()
		try withUnwritableIndex(of: historyStore) { controller.confirmClearHistory() }
		expect(controller, "clear the history, unwritable index", errors: 1)
	}

	/// Nothing here may touch the clipboard, not even when the first saved clip changes.
	static func checkSaved() throws {
		for (name, remove) in savedRemovals {
			var controller = try start()
			remove(controller, 0)
			expect(controller, "\(name), first clip", saved: ["bravo", "charlie"])

			controller = try start(saved: ["alpha"])
			remove(controller, 0)
			expect(controller, "\(name), only clip", saved: [])

			controller = try start()
			try withUnwritableIndex(of: savedStore) { remove(controller, 0) }
			expect(controller, "\(name), unwritable index", errors: 1)
		}

		var controller = try start()
		controller.move(controller.saved.clips[2].id, before: controller.saved.clips[0].id, in: .saved)
		expect(controller, "move to the top of Saved", saved: ["charlie", "alpha", "bravo"])

		controller = try start()
		controller.toggleSaved(clipAt: 1, in: .history)
		expect(controller, "save", saved: ["delta", "alpha", "bravo", "charlie"])

		controller = try start()
		try withUnwritableIndex(of: savedStore) { controller.toggleSaved(clipAt: 1, in: .history) }
		expect(controller, "save, unwritable index", errors: 1)
	}

	static func blobsFolder(of store: ClipStore) -> URL {
		store.directory.appending(path: "blobs", directoryHint: .isDirectory)
	}

	/// The index can't be replaced meanwhile, but the files of the clips could still be deleted.
	static func withUnwritableIndex(of store: ClipStore, _ change: () -> Void) throws {
		try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
		change()
		try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
	}

	/// A controller with these clips and the first history clip on the clipboard.
	static func start(history: [String] = history, saved: [String] = saved) throws -> AppController {
		if fileManager.fileExists(atPath: ClipStore.historyDirectory.path) {
			try fileManager.removeItem(at: ClipStore.historyDirectory)
		}
		UserDefaults.standard.removeObject(forKey: "lastClipboardHash")
		try historyStore.saveIndex(ClipIndex(history: ClipHistory(clips: store(history, in: historyStore))))
		try savedStore.saveIndex(ClipIndex(saved: SavedClips(clips: store(saved, in: savedStore))))
		NSPasteboard.general.copy(history[0])
		let controller = AppController()
		Alerts.errors = []
		// The real alert redraws the open picker. It crashes if the list is shorter than the rows it shows.
		Alerts.onError = { [weak controller] in
			check(controller?.saved.clips.count == saved.count && controller?.history.clips.count == history.count,
				"the list wasn't restored before the error was shown")
		}
		controller.start()
		changeCountAtStart = NSPasteboard.general.changeCount
		return controller
	}

	static func store(_ texts: [String], in store: ClipStore) throws -> [Clip] {
		try store.prepare()
		let pasteboard = NSPasteboard.withUniqueName()
		defer { pasteboard.releaseGlobally() }
		return try texts.map { text in
			pasteboard.copy(text)
			let captured = PasteboardCodec.capture(from: pasteboard, date: .now)!
			try store.writeBlobs(of: captured.clip, items: captured.items, thumbnail: nil)
			return captured.clip
		}
	}

	/// The clipboard always matches the first history clip. `written` is false if it must not even be written again.
	static func expect(
		_ controller: AppController, _ name: String, history: [String] = history, saved: [String] = saved,
		written: Bool = false, errors: Int = 0
	) {
		// Longer than the monitor's poll interval: Pasteup's own write must not be recorded as a new copy.
		if written { RunLoop.current.run(until: .now + 2 * ClipboardMonitor.pollInterval) }
		for (list, clips, store, expected) in [
			("Saved", controller.saved.clips, savedStore, saved), ("History", controller.history.clips, historyStore, history),
		] {
			let texts = clips.map { $0.preview.text ?? "" }
			check(texts == expected, "\(name): \(list) is \(texts), expected \(expected)")
			let stored = try? store.loadIndex()?.clips.map(\.id)
			check(stored == clips.map(\.id), "\(name): the stored index of \(list) differs from the list")
			let blobs = try? fileManager.contentsOfDirectory(atPath: blobsFolder(of: store).path)
			check(blobs.map(Set.init) == Set(clips.map(\.id.uuidString)), "\(name): the stored files of \(list) don't match the list")
		}
		let text = NSPasteboard.general.string(forType: .string)
		check(text == history.first, "\(name): the clipboard is \(text ?? "empty"), expected \(history.first ?? "empty")")
		check((NSPasteboard.general.changeCount != changeCountAtStart) == written,
			"\(name): the clipboard was \(written ? "not written" : "written")")
		check(UserDefaults.standard.string(forKey: "lastClipboardHash") == controller.history.clips.first?.contentHash,
			"\(name): the stored hash isn't the clipboard's, so the next launch would record it as a new copy")
		check(Alerts.errors.count == errors, "\(name): errors \(Alerts.errors), expected \(errors)")
	}

	static func check(_ condition: Bool, _ message: String) {
		guard !condition else { return }
		failures += 1
		print("FAILED \(message)")
	}
}
