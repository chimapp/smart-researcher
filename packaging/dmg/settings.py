# dmgbuild settings for the download disk image. Run through `make dmg`, which passes the app as -D app=PATH.
import os

application = defines["app"]  # noqa: F821 (dmgbuild provides defines)
app_name = os.path.basename(application)

format = "ULFO"
files = [application]
symlinks = {"Applications": "/Applications"}
hide_extension = [app_name]
icon = os.path.join(application, "Contents/Resources/AppIcon.icns")

# The window matches packaging/dmg/background.html: 640 × 400 with the icons either side of its arrow.
background = "packaging/dmg/background.tiff"
window_rect = ((200, 160), (640, 432))  # 400 of content plus the title bar
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
icon_locations = {app_name: (180, 180), "Applications": (460, 180)}
