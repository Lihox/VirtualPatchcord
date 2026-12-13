import os
app = defines['app']
files = [app]
symlinks = {'Applications': '/Applications'}
icon_locations = {os.path.basename(app): (201, 231), 'Applications': (535, 231)}
window_rect = ((150, 140), (740, 450))
icon_size = 82
text_size = 12
background = defines['background']
format = 'UDZO'
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_sidebar = False
show_pathbar = False
