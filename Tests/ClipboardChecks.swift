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

/// These shadow the system functions. Without the permission, pasting never presses ⌘V in the app you're working in, and
/// nothing asks for it.
func AXIsProcessTrusted() -> Bool { false }
func AXIsProcessTrustedWithOptions(_ options: CFDictionary?) -> Bool { false }

extension NSWindow {
	@objc private func stayHidden(_ sender: Any?) {}

	/// The picker can be opened without showing anything or taking the keyboard.
	static func hideAll() {
		method_exchangeImplementations(
			class_getInstanceMethod(NSWindow.self, #selector(makeKeyAndOrderFront))!,
			class_getInstanceMethod(NSWindow.self, #selector(stayHidden))!
		)
	}
}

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

	/// With formatting, so a plain-text paste differs. The text "rich" is copied like in TextEdit: macOS gives these
	/// types back in another order after Pasteup has written them.
	func copy(_ text: String) {
		if text == "rich" {
			declareTypes([.rtf, .string], owner: nil)
			setData(Data(#"{\rtf1\ansi \b rich}"#.utf8), forType: .rtf)
			setString(text, forType: .string)
			return
		}
		clearContents()
		setString(text, forType: .string)
		setString("<b>\(text)</b>", forType: .html)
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
	static var pickerOwner: AppController?

	static func main() throws {
		// The checks delete the clips in the home folder, so they must never run on the real one.
		let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? ""
		guard home.hasSuffix("/.tmp/clipboard-checks-home"), ClipStore.historyDirectory.path.hasPrefix(home + "/") else {
			fatalError("Run Scripts/test-clipboard.sh instead. This isn't a disposable folder: \(ClipStore.historyDirectory.path)")
		}
		NSPasteboard.replaceGeneral()
		NSApplication.shared.setActivationPolicy(.prohibited)
		NSWindow.hideAll()
		// No global hotkey. A registered default isn't stored.
		UserDefaults.standard.register(defaults: ["KeyboardShortcuts_showPicker": false])
		defer { NSPasteboard.general.releaseGlobally() }

		try checkHistory()
		try checkSaved()
		try checkPastingSaved()
		try checkCopying()
		try checkRelaunching()
		try checkOpeningPicker()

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

	/// The pasted clip also goes to the top of the history.
	static func checkPastingSaved() throws {
		for plainText in [false, true] {
			let name = plainText ? "paste from Saved as plain text" : "paste from Saved"
			var controller = try start(stickyRow: 3)
			controller.paste(clipAt: 1, in: .saved, plainText: plainText)
			expect(controller, "\(name), also in History", history: ["bravo", "other", "delta", "alpha", "charlie"],
				saved: ["bravo", "alpha", "charlie"], written: true, plainText: plainText)
			check(controller.initialSelection(in: .history) == 0, "\(name): History isn't back at its first row")

			controller = try start(history: ["other", "delta"])
			controller.paste(clipAt: 1, in: .saved, plainText: plainText)
			expect(controller, "\(name), not in History", history: ["bravo", "other", "delta"],
				saved: ["bravo", "alpha", "charlie"], written: true, plainText: plainText)
			check(Set(controller.history.clips.map(\.id)).isDisjoint(with: controller.saved.clips.map(\.id)),
				"\(name): the lists share a clip, so deleting it from one would break the other")
		}

		var controller = try start(history: ["other", "delta"])
		controller.setCapacity(2)
		controller.paste(clipAt: 0, in: .saved, plainText: false)
		expect(controller, "paste from Saved, full History", history: ["alpha", "other"], written: true)

		controller = try start(history: ["other", "delta"])
		controller.setCapacity(2)
		try withUnwritableIndex(of: historyStore) { controller.paste(clipAt: 1, in: .saved, plainText: false) }
		expect(controller, "paste from Saved, unwritable History index", history: ["other", "delta"], errors: 1)

		controller = try start(history: ["other", "delta"])
		let blobs = blobsFolder(of: historyStore).path
		try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blobs)
		controller.paste(clipAt: 1, in: .saved, plainText: false)
		try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blobs)
		expect(controller, "paste from Saved, can't be added to History", history: ["other", "delta"], errors: 1)
	}

	/// Must run last: the open picker needs its controller, which goes on recording copies.
	static func checkOpeningPicker() throws {
		let controller = try start(stickyRow: 3)
		pickerOwner = controller
		NSPasteboard.general.copy("new")
		controller.showPicker()
		check(controller.history.clips.first?.preview.text == "new" && controller.initialSelection(in: .history) == 0,
			"open the picker right after a copy: the new clip isn't first and highlighted")
	}

	static func checkCopying() throws {
		let controller = try start()
		controller.setCapacity(history.count)
		try withUnwritableIndex(of: historyStore) {
			NSPasteboard.general.copy("new")
			RunLoop.current.run(until: .now + 2 * ClipboardMonitor.pollInterval)
		}
		check(Alerts.errors.count == 1, "copy, full History, unwritable index: errors \(Alerts.errors), expected 1")
		let files = try fileManager.contentsOfDirectory(atPath: blobsFolder(of: historyStore).path)
		let stored = try historyStore.loadIndex()!.clips.map(\.id.uuidString)
		check(Set(stored).isSubset(of: files), "copy, full History, unwritable index: a clip in the stored index lost its files")
	}

	/// A relaunch with an unchanged clipboard must not record it as a new copy.
	static func checkRelaunching() throws {
		let changes: [(name: String, change: (AppController) -> Void, history: [String])] = [
			("delete the first clip", { $0.delete(clipAt: 0, in: .history) }, ["rich", "alpha"]),
			("move to the top", { $0.move($0.history.clips[1].id, before: $0.history.clips[0].id, in: .history) }, ["rich", "other", "alpha"]),
			("paste", { $0.paste(clipAt: 1, in: .history, plainText: false) }, ["rich", "other", "alpha"]),
			("paste as plain text", { $0.paste(clipAt: 1, in: .history, plainText: true) }, ["rich", "other", "alpha"]),
			("clear the history", { $0.confirmClearHistory() }, []),
		]
		for (name, change, expected) in changes {
			change(try start(history: ["other", "rich", "alpha"]))
			let relaunched = AppController()
			relaunched.start()
			let texts = relaunched.history.clips.map { $0.preview.text ?? "" }
			check(texts == expected, "\(name), then relaunch: History is \(texts), expected \(expected)")
		}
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
	static func start(history: [String] = history, saved: [String] = saved, stickyRow: Int = 0) throws -> AppController {
		if fileManager.fileExists(atPath: ClipStore.historyDirectory.path) {
			try fileManager.removeItem(at: ClipStore.historyDirectory)
		}
		for key in ["lastClipboardHash", "historyCapacity"] { UserDefaults.standard.removeObject(forKey: key) }
		try historyStore.saveIndex(ClipIndex(history: ClipHistory(clips: store(history, in: historyStore), stickyRow: stickyRow)))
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

	/// The clipboard always matches the first history clip, or its text after a plain-text paste.
	/// `written` is false if it must not even be written again.
	static func expect(
		_ controller: AppController, _ name: String, history: [String] = history, saved: [String] = saved,
		written: Bool = false, plainText: Bool = false, errors: Int = 0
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
		let onClipboard = PasteboardCodec.capture(from: .general, date: .now)?.clip
		let first = controller.history.clips.first
		if plainText {
			check(onClipboard?.types.contains("public.html") == false, "\(name): the clipboard has formatting")
			check(first?.types.contains("public.html") == true, "\(name): the first History clip lost its formatting")
		} else {
			check(onClipboard?.contentHash == first?.contentHash, "\(name): the clipboard isn't the first History clip")
		}
		check(UserDefaults.standard.string(forKey: "lastClipboardHash") == onClipboard?.contentHash,
			"\(name): the stored hash isn't the clipboard's, so the next launch would record it as a new copy")
		check(Alerts.errors.count == errors, "\(name): errors \(Alerts.errors), expected \(errors)")
	}

	static func check(_ condition: Bool, _ message: String) {
		guard !condition else { return }
		failures += 1
		print("FAILED \(message)")
	}
}
