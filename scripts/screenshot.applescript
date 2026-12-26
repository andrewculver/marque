-- Takes a picture of a whole markdown document, as Marque shows it styled:
-- every line of it, however long. Nothing on screen changes, and Marque
-- does not come to the front. Made so that an agent can look at a page it
-- is designing: change the stylesheet, take the picture, look, repeat.
--
--   osascript scripts/screenshot.applescript page.md page.png
--   osascript scripts/screenshot.applescript page.md page.png 700 dark
--   osascript scripts/screenshot.applescript page.md page.png 900 light other.css
--
-- The arguments are the markdown file, the PNG file to write, and then, if
-- you want: the width of the page in points (900), "light" or "dark" (the
-- appearance of the Mac), and a CSS file to show the document in (the
-- stylesheet Marque would show it in). It prints the path of the picture.
--
-- From a script of your own, it is one line:
--
--   tell application "Marque" to screenshot POSIX file "/a/page.md" to POSIX file "/a/page.png"
--
-- A Marque that may read only what it is given has to be given the folder
-- of the project once, or the picture would be without its images. It says
-- so when it is not: open -a Marque /a
--
-- Marque does more for a script than this. Open its dictionary in Script
-- Editor (File > Open Dictionary…) for the rest: the documents that are
-- open, their markdown, which editor they show, their stylesheet.

on run argv
	if (count of argv) < 2 then
		error "usage: osascript screenshot.applescript document.md picture.png [width] [light|dark] [stylesheet.css]"
	end if

	set documentPath to my absolutePath(item 1 of argv)
	set picturePath to my absolutePath(item 2 of argv)
	set pageWidth to 900
	set pageAppearance to "auto"
	set stylesheetPath to ""
	if (count of argv) > 2 then set pageWidth to (item 3 of argv) as integer
	if (count of argv) > 3 then set pageAppearance to item 4 of argv
	if (count of argv) > 4 then set stylesheetPath to my absolutePath(item 5 of argv)

	-- As files and not as text: Marque may be allowed to read and write
	-- only the files it is handed, and a file named this way is.
	set documentFile to POSIX file documentPath
	set pictureFile to POSIX file picturePath
	if stylesheetPath is "" then
		tell application "Marque"
			return screenshot documentFile to pictureFile width pageWidth appearance pageAppearance
		end tell
	else
		set stylesheetFile to POSIX file stylesheetPath
		tell application "Marque"
			return screenshot documentFile to pictureFile width pageWidth appearance pageAppearance stylesheet stylesheetFile
		end tell
	end if
end run

-- A path as the shell means it: relative to the folder the script was run in.
on absolutePath(somePath)
	if somePath starts with "/" then return somePath
	if somePath starts with "~/" then return (system attribute "HOME") & (text 2 thru -1 of somePath)
	return (system attribute "PWD") & "/" & somePath
end absolutePath
