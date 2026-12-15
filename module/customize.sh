#!/system/bin/sh
# KernelSU runs this inside the flash/install context.
ui_print "- CachyOS Terminal Payload"
ui_print "- On next boot the module checks the Terminal app payload and restores"
ui_print "  CachyOS (root_part.img.gz) if it is missing or stock Debian."
ui_print "- Backup of the stock rootfs is kept as root_part.dist-backup"
