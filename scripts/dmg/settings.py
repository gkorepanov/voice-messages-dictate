# dmgbuild settings for the release disk image (see vm-release.sh): the app alone over a background asking
# to double-click it; VoiceMessagesInstaller then copies it into Applications. Paths are relative to the repo.
# One axis for Finder’s real app icon and the 756 pt artwork. Finder tabs can override window size.
# background.py renders the background images.
import os.path

app = defines['app']
name = os.path.basename(app)
files = [app]
icon = os.path.join(app, 'Contents/Resources/AppIcon.icns')
background = 'scripts/dmg/background.png'
window_rect = ((200, 140), (756, 368))
icon_size = 128
text_size = 12
icon_locations = {name: (378, 122)}
show_sidebar = False
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_tab_view = False
