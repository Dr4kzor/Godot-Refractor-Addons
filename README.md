## GOTO
https://github.com/Dr4kzor/Godot-Dependency-Atlas
# NOW HAS 3D Dependencie view!



# Repo discontinued as https://github.com/Dr4kzor/Godot-Dependency-Atlas its the sucessor
#
#
#
## 2 Addons that will help you refractor your Godot code.
# Disclamer this was all coded acording to my prompts with claude AI with some manual fixes 



## Created Addon to search orphan files leftover in Godot projects

https://github.com/Dr4kzor/Godot-Orphan-Finder

![OrphanFile](Screenshot_20260725-011747_Termux_X11.png)
We do a tree traversal starting from main scene and so on... addons and autoloaded scripts should be also acounted for and fully explored.
Double clicking on the files shown will show them on the editor
This also genereates a log file with all orphans found

## Created Addon to refractor files and folders while searching and replacing the old name inside every single file found
![RefractorAddon](Screenshot_20260724-232839_Godot%20Engine%204.png)
Before the refractor starts it shows what files have a reference to this file. After its done it shows you a full list of changes and lines of code changes. You can press on these to open the files in the editor.
This also genereates a log file with all refractor changes made


