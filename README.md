## 2 Addons that will help you refractor your Godot code.

## Created Addon to search orphan files leftover in Godot projects
![OrphanFile](Screenshot_20260725-011747_Termux_X11.png)

This scans every file and checks sees if any other contains a reference to it in text, then you get a list of all orphans a list of all weak links (only 1 reference). Clicking on any of these will show you the file in the Godot Editor.
This also genereates a log file with all orphans found

## Created Addon to refractor files and folders while searching and replacing the old name inside every single file found
![RefractorAddon](Screenshot_20260724-232839_Godot%20Engine%204.png)

Before the refractor starts it shows what files have a reference to this file. After its done it shows you a full list of changes and lines of code changes. You can press on these to open the files in the editor.
This also genereates a log file with all refractor changes made
