# dmgbuild settings for the release disk image (see vm-release.sh): the app alone over a background asking
# to double-click it; VoiceMessagesInstaller then copies it into Applications. Paths are relative to the repo.
# Finder keeps such windows at least ~920 pt wide, hence the background size. Its label under the icon sits on
# black, so it barely shows (not hide_extensions: its Finder flag on the bundle fails strict code signature checks).
# background.py renders the background images.
import os.path

app = defines['app']
name = os.path.basename(app)
files = [app]
icon = os.path.join(app, 'Contents/Resources/AppIcon.icns')
background = 'scripts/dmg/background.png'
window_rect = ((200, 140), (920, 440))
icon_size = 128
text_size = 12
icon_locations = {name: (460, 175)}
