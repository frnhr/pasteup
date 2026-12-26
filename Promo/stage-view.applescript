-- Sets up the spreadsheet window for a take: bounds, no toolbar or inspector, actual size, and the first empty
-- cell selected, so a single click on the window is enough before pasting.
-- Open the document first with `open -a Numbers`: Numbers is sandboxed and can't open files
-- on other volumes through AppleScript.
-- Usage: osascript stage-view.applescript <left> <top> <right> <bottom>
-- The bounds are global screen coordinates (origin at the top left of the main display).

on run argv
	set windowBounds to {(item 1 of argv) as integer, (item 2 of argv) as integer, (item 3 of argv) as integer, (item 4 of argv) as integer}
	tell application "Numbers"
		activate
		set bounds of (first window whose name starts with "Guest list") to windowBounds
	end tell
	-- The View menu acts on the key window. Reordering windows through Numbers doesn't make one key,
	-- raising it through Accessibility does.
	tell application "System Events" to tell process "Numbers"
		set frontmost to true
		perform action "AXRaise" of (first window whose name starts with "Guest list")
	end tell
	delay 0.6
	-- Menu item titles only update for the new front window while the menu is open.
	tell application "System Events" to tell process "Numbers"
		set viewMenu to menu "View" of menu bar item "View" of menu bar 1
		click menu bar item "View" of menu bar 1
		set toolbarHidden to not (exists menu item "Hide Toolbar" of viewMenu)
		set inspectorHidden to not (exists menu item "Hide Inspector" of menu 1 of menu item "Inspector" of viewMenu)
		key code 53
		if not toolbarHidden then click menu item "Hide Toolbar" of viewMenu
		if not inspectorHidden then click menu item "Hide Inspector" of menu 1 of menu item "Inspector" of viewMenu
		click menu item "Actual Size" of menu 1 of menu item "Zoom" of viewMenu
	end tell
	tell application "Numbers"
		set bounds of (first window whose name starts with "Guest list") to windowBounds
		tell table 1 of active sheet of (first document whose name starts with "Guest list") to set selection range to range "A3"
	end tell
end run
