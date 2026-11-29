-- SPDX-License-Identifier: AGPL-3.0-only
on run arguments
    set volumeFolder to POSIX file (item 1 of arguments) as alias
    tell application "Finder"
        set installWindow to make new Finder window
        set target of installWindow to volumeFolder
        tell installWindow
            set current view to icon view
            set toolbar visible to false
            set statusbar visible to false
            set pathbar visible to false
            set bounds to {180, 120, 802, 472}
        end tell
        set arrangement of icon view options of installWindow to not arranged
        set icon size of icon view options of installWindow to 64
        set text size of icon view options of installWindow to 12
        set shows icon preview of icon view options of installWindow to false
        set displayedFolder to target of installWindow
        set background picture of icon view options of installWindow to file ".background:installer.png" of displayedFolder
        set position of item "WirePin.app" of displayedFolder to {119, 145}
        set position of item "Applications" of displayedFolder to {483, 145}
        update displayedFolder without registering applications
        delay 2
        close installWindow
    end tell
end run
