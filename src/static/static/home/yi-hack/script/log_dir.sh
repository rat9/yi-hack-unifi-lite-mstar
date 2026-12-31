#!/bin/sh
# unifi-lite: sets LOG_DIR, the folder of our logs. On the SD card when there
# is one, else in memory. Never in /home (flash).
if grep -q " /tmp/sd " /proc/mounts; then
    LOG_DIR=/tmp/sd/unifi-lite/log
else
    LOG_DIR=/tmp/unifi-lite/log
fi
mkdir -p $LOG_DIR
