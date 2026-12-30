# Every I-O DATA LANDISK USL-5P: one image for all of them. A box names itself
# usl5p-<last three bytes of its MAC> at boot, so nothing in the image is
# particular to one box and a new box needs no file here. Web page, beacon
# and telnet; no console bridges. The image is the same size whatever the
# card.
#
# Running it: usl5p-9dc000 (the second box, since 2026-12-22). The first box
# still runs usl5p-bridges until it moves to this image and becomes
# usl5p-650d8d.
BOX_BOARD = usl5p

HOSTNAME_MAC_usl5p = usl5p

BEACON_BROKER = 192.168.2.2

# bridged: the serial bridge provider. It reports the USB-serial adapters
# plugged into the box on clank/bridges/<hostname>/state and runs a
# serial2mqtt on one when a client asks (bridgectl, clankercontrol). No
# bridge is started at boot: they are brought up on demand, by USB path or
# serial number, so the ttyUSB numbering no longer matters.
MINIONS = /bin/bridged,192.168.2.2
