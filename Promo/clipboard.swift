// Saves and restores the general pasteboard, so a promo take can put your clipboard back afterwards.
//
//   clipboard save <file.plist>       Writes every item's types and data to a property list.
//   clipboard restore <file.plist>    Puts them back on the pasteboard and checks that they read back the same.
//
// A type without data matters too: password managers mark a password as concealed that way, and without the marker
// Pasteup would record it.
import AppKit

func fail(_ message: String) -> Never {
	FileHandle.standardError.write(Data("clipboard: \(message)\n".utf8))
	exit(1)
}

/// The items as a property list: each one is a list of types in order, with their data if they have any.
func contents(of pasteboard: NSPasteboard) -> [[[String: Any]]] {
	(pasteboard.pasteboardItems ?? []).map { item in
		item.types.map { type in
			var representation: [String: Any] = ["type": type.rawValue]
			representation["data"] = item.data(forType: type)
			return representation
		}
	}
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
	fail("usage: clipboard save|restore <file.plist>")
}
let pasteboard = NSPasteboard.general
let file = URL(filePath: arguments[2])

switch arguments[1] {
case "save":
	let items = contents(of: pasteboard)
	guard items.isEmpty == (pasteboard.types ?? []).isEmpty, items.allSatisfy({ $0.contains { $0["data"] != nil } }) else {
		fail("can't read your clipboard, so it couldn't be put back later")
	}
	let data = try PropertyListSerialization.data(fromPropertyList: items, format: .binary, options: 0)
	// Only for you: the clipboard may hold a password.
	guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
		fail("can't write \(file.path)")
	}
case "restore":
	guard let items = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [[[String: Any]]] else {
		fail("\(file.path) isn't a saved clipboard")
	}
	func type(of representation: [String: Any]) -> NSPasteboard.PasteboardType {
		NSPasteboard.PasteboardType(representation["type"] as? String ?? "")
	}
	pasteboard.clearContents()
	if items.count == 1 {
		// Declaring the types keeps their order. With an NSPasteboardItem, the pasteboard moves the types it derives.
		pasteboard.declareTypes(items[0].map(type), owner: nil)
		for representation in items[0] {
			if let data = representation["data"] as? Data {
				pasteboard.setData(data, forType: type(of: representation))
			}
		}
	} else if !items.isEmpty {
		pasteboard.writeObjects(items.map { representations in
			let item = NSPasteboardItem()
			for representation in representations {
				item.setData(representation["data"] as? Data ?? Data(), forType: type(of: representation))
			}
			return item
		})
	}
	// The same types in the same order, with the saved data. A type saved without data may have some now, because
	// the pasteboard derives text formats from others.
	let restored = contents(of: pasteboard)
	let matches = restored.count == items.count && zip(restored, items).allSatisfy { restoredItem, item in
		restoredItem.map(type) == item.map(type) && zip(restoredItem, item).allSatisfy { restoredType, savedType in
			savedType["data"] == nil || restoredType["data"] as? Data == savedType["data"] as? Data
		}
	}
	guard matches else {
		fail("the restored clipboard differs from the saved one")
	}
	// The pasteboard server may still be reading the data when the process exits.
	Thread.sleep(forTimeInterval: 0.5)
default:
	fail("unknown command \(arguments[1])")
}
