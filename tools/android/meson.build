project('squeeze', version: '0.1.0')
# SQGI copies files under this prefix to the runtime share directory and
# compiles each Squirrel script before recording the APK asset inventory.
dest = get_option('datadir') / 'sqgi-android' / 'runtime' / 'sqgi' / 'squeeze'
install_data('squeeze.nut', install_dir: dest)
install_subdir('src', install_dir: dest)
