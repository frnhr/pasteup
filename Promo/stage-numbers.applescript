-- Builds the promo spreadsheet in Numbers: "Guest list.numbers" with one guest filled in and empty rows below.
-- Numbers only finishes table edits while its window is visible, so the window moves on screen first.
-- Usage: osascript stage-numbers.applescript <output file> <left> <top> <right> <bottom>
-- The bounds are global screen coordinates (origin at the top left of the main display).

on run argv
	set outputFile to item 1 of argv
	set windowBounds to {(item 2 of argv) as integer, (item 3 of argv) as integer, (item 4 of argv) as integer, (item 5 of argv) as integer}
	set tableRows to {{"Name", "Email", "Phone", "Address"}, {"Grace Hopper", "grace@example.com", "+44 20 7946 0142", "7 Harbour Lane, Bristol"}}
	set columnWidths to {140, 170, 160, 230}

	tell application "Numbers"
		activate
		set guestList to make new document with properties {document template:template "Blank"}
		try
			-- Saved right away, so an interrupted take can tell that the document is its own and close it.
			save guestList in (POSIX file outputFile)
			set bounds of front window to windowBounds
			delay 1
			tell active sheet of guestList
				set name to "Spring dinner"
				delete every table
				-- The name is a no-break space: the picker would cut a visible table name in half.
				set guests to make new table with properties {name:character id 160, row count:5, column count:4, header row count:1, header column count:0, footer row count:0}
			end tell
			tell guests
				-- Text, so Numbers doesn't reinterpret the phone numbers.
				set format of cell range to text
				set font size of cell range to 16
				set vertical alignment of cell range to center
				repeat with columnIndex from 1 to 4
					set width of column columnIndex to item columnIndex of columnWidths
				end repeat
				set height of every row to 32
				set position to {0, 30}
			end tell
			repeat with rowIndex from 1 to count of tableRows
				repeat with columnIndex from 1 to 4
					set value of cell columnIndex of row rowIndex of guests to item columnIndex of item rowIndex of tableRows
				end repeat
			end repeat
			-- Width changes select the column; select a cell last, so the document opens at the top left.
			tell guests to set selection range to range "A3"
			save guestList
			close guestList saving no
		on error message number errorNumber
			close guestList saving no
			error message number errorNumber
		end try
	end tell
end run
