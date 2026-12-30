# Every I-O DATA LANDISK USL-5P. A box names itself usl5p-<last three bytes of
# its MAC> at boot, so nothing in the image is particular to one box. Web page,
# beacon, telnet and bridged.
BOX_BOARD = usl5p

HOSTNAME_MAC_usl5p = usl5p

BEACON_BROKER = 192.168.2.2

# bridged reports the box's USB-serial adapters on
# clank/bridges/<hostname>/state and runs a serial2mqtt on one when a client
# asks (bridgectl). No bridge is started at boot.
MINIONS = /bin/bridged,192.168.2.2
