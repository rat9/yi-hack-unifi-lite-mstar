#!/bin/sh

SYSTEM_CONF_FILE="/home/yi-hack/etc/system.conf"
CAMERA_CONF_FILE="/home/yi-hack/etc/camera.conf"

PARMS1="
UNIFI_LITE_CONF=1
HTTPD=yes
TELNETD=no
SSHD=no
FTPD=no
BUSYBOX_FTPD=no
MDNSD=no
DISABLE_CLOUD=yes
REC_WITHOUT_CLOUD=no
MQTT=no
RTSP=yes
RTSP_ALT=standard
RTSP_STREAM=high
RTSP_AUDIO=no
SPEAKER_AUDIO=no
SNAPSHOT=yes
SNAPSHOT_VIDEO=no
SNAPSHOT_LOW=yes
TIMELAPSE=no
TIMELAPSE_FTP=no
TIMELAPSE_FTP_SAME_NAME=no
TIMELAPSE_DT=60
TIMELAPSE_VDT=
ONVIF=yes
ONVIF_WSDD=yes
ONVIF_PROFILE=high
ONVIF_WM_SNAPSHOT=no
ONVIF_AUDIO_BC=NONE
ONVIF_ENABLE_MEDIA2=no
ONVIF_ENABLE_IMAGING=no
ONVIF_EMPTY_IF_UNKNOWN=no
ONVIF_FAULT_IF_UNKNOWN=no
ONVIF_FAULT_IF_SET=no
ONVIF_SYNOLOGY_NVR=no
TIME_OSD=yes
NTPD=yes
NTP_SERVER=pool.ntp.org
PROXYCHAINSNG=no
RTSP_PORT=554
HTTPD_PORT=80
USERNAME=
PASSWORD=
EVENTS_TIME=autodetect
FREE_SPACE=0
FTP_UPLOAD=no
FTP_HOST=
FTP_DIR=
FTP_DIR_TREE=no
FTP_USERNAME=
FTP_PASSWORD=
FTP_FILE_DELETE_AFTER_UPLOAD=yes
SSH_PASSWORD=
CRONTAB=
DEBUG_LOG=no
STATIC_IP=
STATIC_MASK=
STATIC_GW=
STATIC_DNS1=
STATIC_DNS2="

PARMS2="
UNIFI_LITE_CONF=1
SWITCH_ON=yes
SAVE_VIDEO_ON_MOTION=yes
SENSITIVITY=low
BABY_CRYING_DETECT=no
SOUND_DETECTION=no
SOUND_SENSITIVITY=80
LED=no
ROTATE=no
IR=yes
CRUISE=no"


# unifi-lite: config files from another firmware (the original yi-hack, or a
# copy from an older card) are not trusted. Only the settings listed in
# KEEP_* are taken over; everything else goes back to the UniFi-Lite
# defaults below. Our own files carry the UNIFI_LITE_CONF key. A legacy file
# is kept in etc/legacy/ for reference, never read again.
# Wi-Fi network name and password are not in these files: the camera keeps
# them in its own flash. The hostname (etc/hostname) and the time zone
# (etc/TZ) have their own files, also kept.
CONF_MARK="UNIFI_LITE_CONF=1"
LEGACY_DIR=/home/yi-hack/etc/legacy
KEEP_SYSTEM="USERNAME PASSWORD STATIC_IP STATIC_MASK STATIC_GW STATIC_DNS1 STATIC_DNS2"
KEEP_CAMERA="ROTATE"

import_legacy()
{
    local FILE=$1
    local KEEP=$2
    local NEW=$FILE.new
    if [ ! -s $FILE ] || grep -q "^$CONF_MARK" $FILE; then
        return
    fi
    mkdir -p $LEGACY_DIR
    cp $FILE $LEGACY_DIR/${FILE##*/}.$(date +%Y%m%d%H%M%S)
    echo "$CONF_MARK" > $NEW
    for K in $KEEP; do
        grep -m1 "^$K=" $FILE >> $NEW
    done
    mv -f $NEW $FILE
    echo "check_conf: imported only $KEEP from legacy ${FILE##*/}"
}

if [ ! -f $SYSTEM_CONF_FILE ]; then
    touch $SYSTEM_CONF_FILE
fi
import_legacy $SYSTEM_CONF_FILE "$KEEP_SYSTEM"
if [ -f $CAMERA_CONF_FILE ]; then
    import_legacy $CAMERA_CONF_FILE "$KEEP_CAMERA"
fi

for i in $PARMS1
do
    if [ ! -z "$i" ]; then
        PAR=$(echo "$i" | cut -d= -f1)
        MATCH=$(cat $SYSTEM_CONF_FILE | grep ^$PAR=)
        if [ -z "$MATCH" ]; then
            echo "$i" >> $SYSTEM_CONF_FILE
        fi
    fi
done

# unifi-lite: settings forced on every boot, whatever the web page or an
# old system.conf says. Cloud stays off, removed features stay off, and
# only the working RTSP server is used. /home is flash: a line is written
# only if it is not right yet.
LOCKED="
DISABLE_CLOUD=yes
REC_WITHOUT_CLOUD=no
TELNETD=no
FTPD=no
BUSYBOX_FTPD=no
MDNSD=no
MQTT=no
RTSP_ALT=standard
RTSP_AUDIO=no
SPEAKER_AUDIO=no
SNAPSHOT_VIDEO=no
TIMELAPSE=no
FTP_UPLOAD=no
PROXYCHAINSNG=no
ONVIF_WM_SNAPSHOT=no
ONVIF_AUDIO_BC=NONE
TIME_OSD=yes
CRONTAB=
HTTPD=yes
RTSP=yes
ONVIF=yes
ONVIF_WSDD=yes"

FILE=$SYSTEM_CONF_FILE
for i in $LOCKED
do
    if [ ! -z "$i" ]; then
        grep -qxF "$i" $FILE && continue
        PAR=$(echo "$i" | cut -d= -f1)
        if grep -q "^$PAR=" $SYSTEM_CONF_FILE; then
            sed -i "s|^$PAR=.*|$i|" $SYSTEM_CONF_FILE
        else
            echo "$i" >> $SYSTEM_CONF_FILE
        fi
    fi
done

if [ ! -f $CAMERA_CONF_FILE ]; then
    touch $CAMERA_CONF_FILE
fi
for i in $PARMS2
do
    if [ ! -z "$i" ]; then
        PAR=$(echo "$i" | cut -d= -f1)
        MATCH=$(cat $CAMERA_CONF_FILE | grep ^$PAR=)
        if [ -z "$MATCH" ]; then
            echo "$i" >> $CAMERA_CONF_FILE
        fi
    fi
done

# unifi-lite: camera settings forced on every boot. AI detections need a Yi
# cloud plan, sound detection and PTZ features are not used. Motion detection
# stays on: it is what sends ONVIF motion events to UniFi Protect.
# The camera on/off switch is not on the web page any more: it stays on.
LOCKED_CAM="
SWITCH_ON=yes
BABY_CRYING_DETECT=no
SOUND_DETECTION=no
CRUISE=no"

FILE=$CAMERA_CONF_FILE
for i in $LOCKED_CAM
do
    if [ ! -z "$i" ]; then
        grep -qxF "$i" $FILE && continue
        PAR=$(echo "$i" | cut -d= -f1)
        if grep -q "^$PAR=" $CAMERA_CONF_FILE; then
            sed -i "s|^$PAR=.*|$i|" $CAMERA_CONF_FILE
        else
            echo "$i" >> $CAMERA_CONF_FILE
        fi
    fi
done

