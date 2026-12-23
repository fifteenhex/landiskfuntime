# The first I-O DATA LANDISK USL-5P, as it runs today. It carries the serial
# consoles of the boards that have no network of their own and bridges them
# to MQTT. MAC 00:a0:b0:65:0d:8d, 64 MB CompactFlash.
#
# TEMPORARY: this box is to move to the one image every USL-5P runs
# (boxes/usl5p.mk), named usl5p-650d8d after its MAC like the others. Until
# then this file rebuilds what it has; it is not built by CI, and goes when
# the box has moved. Build it with `make BOX=usl5p-bridges`.
#
# This is what its card runs: the environment it builds is the one archived
# from the card on 2026-11-18 (files/landisk/roots/usl5p-u-boot-20261118-sda3.env)
# apart from the comments. Change it when the box is changed, not before.
BOX_BOARD = usl5p

# It keeps the fixed name it has always had. Named after its MAC it would be
# usl5p-650d8d, which moves its beacon and everything that watches it; that is
# a decision for the bench, not for a rebuild.
HOSTNAME_MAC_usl5p =
HOSTNAME_usl5p     = usl5p

BEACON_BROKER = 192.168.2.2

# The consoles it bridges, as minions so a reboot brings them back. Arguments
# with commas for spaces (u-boot.env cannot carry quotes). The ttyUSB numbers
# are enumeration order and NOT stable across a reboot; see usl5p-handoff.md
# for the re-enumeration that puts them back. ttyUSB1 is the MVME147's FT232R
# and ttyUSB2 the T-SH7706LSR's PL2303; -d 100 because MES has no flow control.
# smolwebui_console puts the consoles on the web page by subscribing to the
# same topics.
#
# Not deployed yet: Breadbee=breadbee/serial:lf on the console page (the
# Breadbee's CH340 is on this box as ttyUSB3, unbridged). smold has eight
# minion slots and these fill them, so the E17's and the AVME-352's bridges
# are started by hand.
MINIONS = /bin/serial2mqtt,-b,9600,-m,ascii,/dev/ttyUSB1,192.168.2.2,m68k/mvme147/serial \
	  /bin/serial2mqtt,-b,115200,-m,ascii,-d,100,/dev/ttyUSB2,192.168.2.2,sh7706lsr/serial \
	  /bin/smolwebui_console,-r,18,192.168.2.2,MVME147=m68k/mvme147/serial,T-SH7706LSR=sh7706lsr/serial:lf,E17=m68k/e17/serial
