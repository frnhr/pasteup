#!/bin/bash
# Records the promo scenes with real input. Don't touch the mouse or keyboard while it runs.
#
#   Promo/take.sh [hero|arrange|stills]...   Records the given scenes, or all three.
#   Promo/take.sh restore                    Puts your setup back if a take was killed before it could.
#
# Results, replaced only when a scene succeeds:
#   build/promo/hero, build/promo/arrange    raw.mov and events.json, for compose.sh
#   build/promo/stills                       picker.png, saved.png and settings.png
#
# Your Pasteup history isn't touched: the scenes run a second Pasteup process with its own home folder and demo clips.
# Your Pasteup and Wispr Flow (its shortcut collides with ⌃⌘V) are quit meanwhile and started again afterwards, and
# your clipboard and Pasteup's preferences are put back. The demo apps get their light appearance, font and
# hotkey as launch arguments, so no system or app settings change.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
promo="$root/build/promo"
state="$promo/state"
home="$promo/home"
domain=com.franhrzenjak.pasteup
wispr="/Applications/Wispr Flow.app/Contents/MacOS/Wispr Flow"

# Existing window state isn't touched (ApplePersistenceIgnoreState), light appearance, no wallpaper tint, no scroll bars.
arguments=(-ApplePersistenceIgnoreState YES -NSRequiresAquaSystemAppearance YES -AppleReduceDesktopTinting YES
	-AppleShowScrollBars WhenScrolling)

fail() {
	echo "take: $*" >&2
	exit 1
}

# Waits up to 10 s until a command succeeds.
wait_until() {
	for _ in $(seq 1 100); do
		if "$@" >/dev/null 2>&1; then return 0; fi
		sleep 0.1
	done
	return 1
}
no_process() { ! pgrep "$@"; }

# The demo processes are recognized by their launch arguments, so yours are never quit by mistake.
demo_pasteup='^/Applications/Pasteup.app/Contents/MacOS/Pasteup .*-historyCapacity 50'
demo_textedit='^/System/Applications/TextEdit.app/Contents/MacOS/TextEdit .*-NSFixedPitchFontSize 22'
quit_demo() {
	pkill -f "$1" || true
	wait_until no_process -f "$1"
}

# Closes the demo documents, and quits Numbers unless it has another document open.
quit_numbers() {
	pgrep -x Numbers >/dev/null || return 0
	osascript - "$promo/" >/dev/null <<-'APPLESCRIPT'
		on run argv
			tell application "Numbers"
				repeat with documentIndex from (count of documents) to 1 by -1
					set documentFile to file of document documentIndex
					if documentFile is not missing value then
						if POSIX path of (documentFile as alias) starts with (item 1 of argv) then close document documentIndex saving no
					end if
				end repeat
				if (count of documents) is 0 then quit
			end tell
		end run
	APPLESCRIPT
}

start_wispr() {
	wait_until no_process -f "^$wispr" || return 1
	# By bundle ID: Wispr Flow bundles a helper app with the same name, which `open -a` would pick.
	open -g -b com.electron.wispr-flow && wait_until pgrep -f "^$wispr"
}
start_your_pasteup() {
	# It would record a clipboard that isn't yours, or start with the demo's preferences.
	[ ! -e "$state/clipboard.plist" ] && [ ! -e "$state/preferences.plist" ] || return 1
	# Your clipboard was on Pasteup's list before the take, so it isn't a new copy. The pasteboard may have derived
	# other text formats this time, which changes the hash that Pasteup checks at launch.
	local hash
	hash="$("$promo/seed" hash)" || return 1
	if [ -n "$hash" ]; then defaults write "$domain" lastClipboardHash -string "$hash" || return 1; fi
	open -g -a /Applications/Pasteup.app && wait_until pgrep -x Pasteup
}

# Puts everything back that's noted in the state folder. Each note is removed once its step succeeded, so
# running this again repeats only what failed.
restore() {
	set +e
	trap - EXIT
	trap '' INT TERM HUP PIPE
	rm -rf "${state:?}.new"
	if [ -n "${recorder:-}" ]; then
		kill "$recorder" 2>/dev/null
		wait "$recorder" 2>/dev/null
	fi
	[ -d "$state" ] || return 0

	local failed=0
	# put_back <note> <command>...
	put_back() {
		local note="$1"
		shift
		[ -e "$state/$note" ] || return 0
		if "$@"; then
			rm -f "${state:?}/${note:?}"
		else
			echo "take: restoring failed at: $note" >&2
			failed=1
		fi
	}
	"$promo/record" release
	quit_demo "$demo_textedit"
	quit_demo "$demo_pasteup"
	put_back numbers quit_numbers
	put_back clipboard.plist "$promo/clipboard" restore "$state/clipboard.plist"
	put_back preferences.plist defaults import "$domain" "$state/preferences.plist"
	put_back pasteup start_your_pasteup
	put_back wispr start_wispr
	rm -rf "${promo:?}/home"
	if [ "$failed" = 0 ]; then
		rm -rf "${promo:?}/state"
		echo "take: your clipboard, Pasteup and other apps are back"
	else
		echo "take: what's missing is noted in $state; run Promo/take.sh restore to try again" >&2
	fi
	afplay /System/Library/Sounds/Glass.aiff
	return "$failed"
}

if [ -d "$state" ]; then
	running="$(cat "$state/pid")"
	if ps -o command= -p "$running" | grep -q "take\.sh"; then
		fail "a take is still running (process $running)"
	fi
	[ "${1:-}" = restore ] || fail "an earlier take was interrupted; run Promo/take.sh restore first"
fi
if [ "${1:-}" = restore ]; then
	[ -d "$state" ] || fail "nothing to restore"
	restore
	exit
fi

scenes=("$@")
if [ ${#scenes[@]} = 0 ]; then scenes=(stills arrange hero); fi
for scene in "${scenes[@]}"; do
	case "$scene" in
		hero | arrange | stills) ;;
		*) fail "unknown scene $scene" ;;
	esac
done

# --- Checks and preparation that change nothing of yours

[ -d /Applications/Pasteup.app ] || fail "install Pasteup first (make install)"
mkdir -p "$promo"

for tool in record clipboard; do
	if [ ! -x "$promo/$tool" ] || [ "$root/Promo/$tool.swift" -nt "$promo/$tool" ]; then
		swiftc -swift-version 5 -O "$root/Promo/$tool.swift" -o "$promo/$tool"
	fi
done
swift build --package-path "$root/Packages/PasteupCore" >/dev/null
modules="$root/Packages/PasteupCore/.build/debug"
swiftc -parse-as-library -swift-version 6 -default-isolation MainActor -I "$modules/Modules" \
	"$modules"/PasteupCore.build/*.swift.o "$root/Pasteup/Clipboard/PasteboardCodec.swift" \
	"$root/Pasteup/Storage/ClipStore.swift" "$root/Promo/seed.swift" -o "$promo/seed"

"$promo/record" check
# Keep the display awake until this script ends.
caffeinate -d -w $$ &
bounds="$("$promo/record" layout)"
read -r -a layout <<< "$bounds"
[ ${#layout[@]} = 8 ] || fail "unexpected layout: $bounds"

if [[ " ${scenes[*]} " == *" hero "* ]]; then
	if pgrep -x Numbers >/dev/null; then fail "quit Numbers first, so the take can't touch your documents"; fi
	# macOS asks once each whether System Events and Numbers may be controlled; better now than in the middle of a take.
	echo "take: if macOS asks whether System Events or Numbers may be controlled, click Allow"
	osascript -e 'with timeout of 600 seconds' -e 'tell application "System Events" to get name of first process' -e 'end timeout' >/dev/null
	open -g -j -a Numbers --args "${arguments[@]}"
	wait_until pgrep -x Numbers || fail "Numbers didn't start"
	osascript -e 'with timeout of 600 seconds' -e 'tell application "Numbers" to count documents' -e 'end timeout' >/dev/null
	quit_numbers
	wait_until no_process -x Numbers || fail "Numbers didn't quit; it may have a document open"
fi

echo "take: hands off the mouse and keyboard in 5 seconds (Ctrl-C to cancel)"
afplay /System/Library/Sounds/Ping.aiff
sleep 5

# --- From here on, everything is put back on exit

trap 'status=$?; restore || status=1; exit $status' EXIT
trap 'exit 130' INT TERM HUP
# Complete before it counts, so an interruption here leaves nothing half saved.
rm -rf "${state:?}.new"
mkdir -m 700 "$state.new"
echo $$ > "$state.new/pid"
"$promo/clipboard" save "$state.new/clipboard.plist"
defaults export "$domain" "$state.new/preferences.plist"
if pgrep -x Pasteup >/dev/null; then touch "$state.new/pasteup"; fi
if pgrep -f "^$wispr" >/dev/null; then touch "$state.new/wispr"; fi
mv "$state.new" "$state"

# Wispr Flow ignores the AppleScript quit command; SIGTERM quits it normally.
pkill -TERM -f "^$wispr" || true
wait_until no_process -f "^$wispr" || fail "Wispr Flow didn't quit"

# Starts a Pasteup process with the demo clips of a scene in its own home folder.
start_pasteup() {
	pkill -x Pasteup || true
	wait_until no_process -x Pasteup || fail "Pasteup didn't quit"
	rm -rf "${promo:?}/home"
	mkdir -p "$home/Library"
	CFFIXED_USER_HOME="$home" "$promo/seed" "$1" "$home"
	# The hotkey is ⌃⌘V. Launch arguments are parsed as property lists, so the JSON is wrapped as a string.
	open -g -n -a /Applications/Pasteup.app --env CFFIXED_USER_HOME="$home" --args "${arguments[@]}" \
		-AppleKeyboardUIMode 0 -historyCapacity 50 \
		-KeyboardShortcuts_showPicker '<string>{"carbonKeyCode":9,"carbonModifiers":4352}</string>'
	wait_until pgrep -x Pasteup || fail "Pasteup didn't start"
	sleep 1.5
}

# Runs the recorder in the background, so a signal to this script is handled at once.
record() {
	"$promo/record" "$@" &
	recorder=$!
	wait "$recorder"
	recorder=
}

demo_clips() {
	jq -r '[.clips[].preview | .text // "color"] | join(" | ")' "$home/Library/Application Support/Pasteup/history.json"
}

expect() {
	[ "$2" = "$3" ] || fail "$1 is \"$2\", expected \"$3\""
}

stage_hero() {
	# A separate TextEdit process: yours keeps running and keeps its windows.
	cp "$root/Promo/Message from Ada.txt" "$promo/take/"
	open -n -a TextEdit "$promo/take/Message from Ada.txt" --args "${arguments[@]}" \
		-NSFixedPitchFont HelveticaNeue -NSFixedPitchFontSize 22
	wait_until pgrep -f "$demo_textedit" || fail "TextEdit didn't start"

	touch "$state/numbers"
	if [ ! -e "$promo/stage/Guest list.numbers" ] || [ "$root/Promo/stage-numbers.applescript" -nt "$promo/stage/Guest list.numbers" ]; then
		rm -rf "${promo:?}/stage"
		mkdir -p "$promo/stage/new"
		open -a Numbers --args "${arguments[@]}"
		wait_until osascript -e 'tell application "Numbers" to count documents' || fail "Numbers didn't start"
		osascript "$root/Promo/stage-numbers.applescript" "$promo/stage/new/Guest list.numbers" "${layout[@]:4:4}"
		quit_numbers
		wait_until no_process -x Numbers || fail "Numbers didn't quit after building the spreadsheet"
		mv "$promo/stage/new/Guest list.numbers" "$promo/stage/"
	fi
	ditto "$promo/stage/Guest list.numbers" "$promo/take/Guest list.numbers"
	open -a Numbers "$promo/take/Guest list.numbers" --args "${arguments[@]}"
	wait_until osascript -e 'tell application "Numbers" to get first window whose name starts with "Guest list"' ||
		fail "Numbers didn't open the spreadsheet"
	sleep 1
	osascript "$root/Promo/stage-view.applescript" "${layout[@]:0:4}" >/dev/null
}

for scene in "${scenes[@]}"; do
	echo "take: $scene"
	rm -rf "${promo:?}/take"
	mkdir -p "$promo/take/result"
	start_pasteup "$scene"
	case "$scene" in
		hero)
			stage_hero
			record hero "$promo/take/result" "$promo/take/Message from Ada.txt" "$(pgrep -f "$demo_textedit")"
			expect "the pasted row" "$(osascript -e 'tell application "Numbers" to tell table 1 of active sheet of (first document whose name starts with "Guest list")' \
				-e 'set AppleScript'"'"'s text item delimiters to " | "' -e 'return (value of cells 1 thru 4 of row 3) as text' -e 'end tell')" \
				"Ada Lovelace | ada@example.com | +44 20 7946 0958 | 221B Baker Street, London"
			quit_demo "$demo_textedit"
			quit_numbers
			rm -f "${state:?}/numbers"
			;;
		arrange)
			record arrange "$promo/take/result"
			expect "the arranged history" "$(demo_clips)" \
				"221B Baker Street, London | +44 20 7946 0958 | ada@example.com | Ada Lovelace | color | https://status.example.com/incidents/4821"
			;;
		stills)
			record stills "$promo/take/result"
			;;
	esac
	rm -rf "${promo:?}/${scene:?}"
	mv "$promo/take/result" "$promo/$scene"
	echo "take: $scene is OK"
done
