# yi-hack UniFi-Lite for Yi 1080p Home (y203c)

A slim version of [yi-hack-MStar](https://github.com/roleoroleo/yi-hack-MStar)
0.5.8 by roleoroleo that turns the Yi 1080p Home with serial prefix **y203c**
into a plain RTSP/ONVIF camera for UniFi Protect.

**Status: not yet tested on a real camera.** The scripts, web pages, updater
and motion events were tested with the camera's own programs in an emulator.
The new video server was tested with recorded test video. Real camera video,
Wi-Fi, flashing and the backup card need a first test on one camera.

Only for y203c with original base firmware 4.5.0*. This hack is written to
the camera's flash, not run from the SD card. The wrong image can brick a
camera.

## What is different from yi-hack-MStar
- Yi cloud always off. Cloud hosts are really blocked (0.5.8 asks DNS first
  and ignores its own block list).
- Video and motion only: no audio, FTP, telnet, MQTT, recording pages, PTZ or
  timelapse. SSH is off by default.
- Watchdog for the video server, its two video grabbers, ONVIF events and
  discovery, `rmm` and Wi-Fi. It tolerates short Wi-Fi drops. Its log is on the
  SD card (`unifi-lite/log/wd.log`), never in flash, and stays under 64 KB.
- Motion messages are read without the 500 ms pause that made motion stick.
- Clock is set before video starts; time zone survives updates.
- Snapshots for ONVIF are low resolution to spare the processor.
- New Status page, watchdog log and firmware upload in the web interface.
  Updates are checked for model, size and MD5 before they reach the
  bootloader, and firmware files are moved off the SD root after installing.

- Video server and grabber: the fixes yi-hack-MStar made after 0.5.8 (a key
  frame over 256 KB overflowed the grabber's buffer), plus ours: a viewer on a weak
  link loses whole frames instead of building up delay, and a new viewer
  never gets old video first.
- ONVIF server: newer version with crash fixes, plus the UniFi-Lite patch for
  event subscriptions and Wi-Fi reconnects.

## Install
Use a FAT32 card of 32 GB or less.

1. **Back up first.** Copy the folder `backup-card/Factory` to the root of the
   card, put it in the unplugged camera and plug it in. Wait 10 minutes, unplug,
   and check for `yi-backup/DONE.txt`. Copy `yi-backup` to a safe, private
   place: it holds your Wi-Fi password. No `DONE.txt`: stop here.
2. Delete `Factory` and `yi-backup` from the card.
3. Unpack `y203c_<version>.tgz` and copy the three files to the root of the card.
4. Put the card in the unplugged camera, plug it in and wait 10 minutes without
   unplugging. Leave the card in.
5. Open `http://<camera address>` and set a user name, password and time zone.

Later updates: Maintenance page, Firmware update.

## Go back or recover
If the bootloader still works, copy `sys_y203c` and `home_y203c` to the root of
the card and repeat step 4, using either the files in `yi-backup/restore`
(original firmware) or the official yi-hack-MStar 0.5.8 release. Remove them
from the card afterwards. If the bootloader itself is damaged, recovery needs
soldering.

## Build
1. `scripts/compile_programs.sh <inputs folder>` compiles the video and ONVIF
   servers. The inputs (compiler and library sources) are listed in
   `scripts/build-inputs.sha256`.
2. As root: `scripts/build_unifi.sh <folder with the official 0.5.8 sys_y203c and home_y203c>`.

License and credits: see [README.upstream.md](README.upstream.md) and LICENSE.
