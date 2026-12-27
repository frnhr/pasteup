import Foundation

/// The clip stack and the sticky-row rule.
///
/// Sticky row: pasting the clip at row k moves it to the top and remembers k. The next time the picker
/// opens, row k is highlighted again (now a different clip), unless a new copy or a paste from the saved
/// list happened in between, which resets the sticky row to 0. Repeated hotkey → Enter therefore pastes
/// the history in copy order.
public struct ClipHistory: Sendable {
	/// A copy identical to the top clip within this many seconds of the previous copy is skipped.
	public static let duplicateWindow: TimeInterval = 2
	public static let defaultCapacity = 50
	/// The capacities the user can choose.
	public static let capacityRange = 1...1000

	public enum CaptureResult: Equatable, Sendable {
		case inserted(evicted: [Clip])
		case skippedDuplicate
	}

	private struct CopyEvent: Sendable {
		var contentHash: String
		var date: Date
	}

	public private(set) var clips: [Clip]
	public private(set) var stickyRow: Int
	public private(set) var capacity: Int
	/// Last external copy, including skipped duplicates, so the window slides with repeated copies.
	private var lastCopy: CopyEvent?

	/// Does not trim; call `setCapacity(_:)` afterwards to apply the configured size.
	public init(clips: [Clip] = [], stickyRow: Int = 0) {
		self.clips = clips
		self.capacity = Self.defaultCapacity
		self.stickyRow = max(0, min(stickyRow, clips.count - 1))
	}

	/// The row to highlight when the picker opens.
	public var initialSelection: Int? {
		clips.isEmpty ? nil : min(stickyRow, clips.count - 1)
	}

	public func index(of id: Clip.ID) -> Int? {
		clips.firstIndex { $0.id == id }
	}

	public func index(ofContentHash contentHash: String) -> Int? {
		clips.firstIndex { $0.contentHash == contentHash }
	}

	/// A copy made by the user in another app.
	public mutating func capture(_ clip: Clip) -> CaptureResult {
		defer { lastCopy = CopyEvent(contentHash: clip.contentHash, date: clip.capturedAt) }
		if let lastCopy,
		   lastCopy.contentHash == clip.contentHash,
		   clip.capturedAt.timeIntervalSince(lastCopy.date) < Self.duplicateWindow,
		   clips.first?.contentHash == clip.contentHash {
			return .skippedDuplicate
		}
		return .inserted(evicted: insertAtTop(clip))
	}

	/// The clipboard content found at app launch, which may have been copied while the app wasn't running.
	public mutating func captureAtLaunch(_ clip: Clip) -> CaptureResult {
		defer { lastCopy = CopyEvent(contentHash: clip.contentHash, date: clip.capturedAt) }
		if clips.first?.contentHash == clip.contentHash {
			return .skippedDuplicate
		}
		return .inserted(evicted: insertAtTop(clip))
	}

	/// Moves the clip at `index` (full-list index) to the top and remembers `index` as the sticky row.
	@discardableResult
	public mutating func paste(at index: Int) -> Clip {
		precondition(clips.indices.contains(index), "paste index \(index) out of range 0..<\(clips.count)")
		let clip = clips.remove(at: index)
		clips.insert(clip, at: 0)
		stickyRow = index
		return clip
	}

	/// A clip pasted from the saved list. Moves the clip with the same content to the top, or inserts this one if
	/// there is none, and resets the sticky row like a new copy does. Returns the evicted clips.
	public mutating func pasteSaved(_ clip: Clip) -> [Clip] {
		let existing = index(ofContentHash: clip.contentHash).map { clips.remove(at: $0) }
		return insertAtTop(existing ?? clip)
	}

	/// Moves a stable ID before another ID, or to the end for nil. Missing IDs are a no-op.
	/// Arranging selects and remembers the moved clip; subsequent pastes retain the sticky-row rule.
	@discardableResult
	public mutating func move(_ id: Clip.ID, before destination: Clip.ID?) -> Bool {
		guard id != destination, let source = clips.firstIndex(where: { $0.id == id }),
		      destination == nil || clips.contains(where: { $0.id == destination }) else { return false }
		let clip = clips.remove(at: source)
		let target = destination.flatMap { id in clips.firstIndex { $0.id == id } } ?? clips.count
		clips.insert(clip, at: target)
		stickyRow = target
		return true
	}

	@discardableResult
	public mutating func delete(at index: Int) -> Clip {
		precondition(clips.indices.contains(index), "delete index \(index) out of range 0..<\(clips.count)")
		let clip = clips.remove(at: index)
		stickyRow = clampedRow(stickyRow)
		return clip
	}

	/// The capacity for a stored preference: the default if it's missing or out of range.
	public static func capacity(stored: Int?) -> Int {
		guard let stored, capacityRange.contains(stored) else { return defaultCapacity }
		return stored
	}

	/// Returns the clips evicted by a smaller capacity.
	public mutating func setCapacity(_ newCapacity: Int) -> [Clip] {
		precondition(newCapacity >= 1, "capacity must be at least 1")
		capacity = newCapacity
		return trimToCapacity()
	}

	public mutating func removeAll() -> [Clip] {
		let removed = clips
		clips = []
		stickyRow = 0
		return removed
	}

	private mutating func insertAtTop(_ clip: Clip) -> [Clip] {
		clips.insert(clip, at: 0)
		stickyRow = 0
		return trimToCapacity()
	}

	private mutating func trimToCapacity() -> [Clip] {
		guard clips.count > capacity else { return [] }
		let evicted = Array(clips[capacity...])
		clips.removeLast(clips.count - capacity)
		stickyRow = clampedRow(stickyRow)
		return evicted
	}

	private func clampedRow(_ row: Int) -> Int {
		max(0, min(row, clips.count - 1))
	}
}
