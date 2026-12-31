#!/bin/sh

CONF_FILE="etc/system.conf"

YI_PREFIX="/home/app"
YI_HACK_PREFIX="/home/yi-hack"
START_STOP_SCRIPT=$YI_HACK_PREFIX/script/service.sh

YI_HACK_VER=$(cat /home/yi-hack/version)
MODEL_SUFFIX=$(cat /home/yi-hack/model_suffix)

get_config()
{
    key=$1
    grep -w $1 $YI_HACK_PREFIX/$CONF_FILE | cut -d "=" -f2-
}

start_buffer()
{
    # Trick to start circular buffer filling
    ./cloud &
    IDX=`hexdump -n 16 /dev/fshare_frame_buf | awk 'NR==1{print $8}'`
    N=0
    while [ "$IDX" -eq "0000" ] && [ $N -lt 60 ]; do
        IDX=`hexdump -n 16 /dev/fshare_frame_buf | awk 'NR==1{print $8}'`
        N=$(($N+1))
        sleep 0.2
    done
    killall cloud
    ipc_cmd -x
}

log()
{
    if [ "$DEBUG_LOG" == "yes" ]; then
        echo $1 >> /tmp/sd/hack_debug.log

        if [ "$2" == "1" ]; then
            echo "" >> /tmp/sd/hack_debug.log
            ps >> /tmp/sd/hack_debug.log
            echo "" >> /tmp/sd/hack_debug.log
            free >> /tmp/sd/hack_debug.log
            echo "" >> /tmp/sd/hack_debug.log
        fi
    fi
}

DEBUG_LOG=$(get_config DEBUG_LOG)
rm -f /tmp/sd/hack_debug.log

log "Starting system.sh"

export PATH=$PATH:/home/base/tools:/home/yi-hack/bin:/home/yi-hack/sbin
export LD_LIBRARY_PATH=$LD_LIBRARY_PATH:/home/lib:/home/yi-hack/lib

ulimit -s 1024

if [ -d /sys/class/net/eth0/ ]; then
    echo 1500 > /sys/class/net/eth0/mtu
fi
if [ -d /sys/class/net/wlan0/ ]; then
    echo 1500 > /sys/class/net/wlan0/mtu
fi

mount --bind /home/yi-hack/script/wifidhcp.sh /home/app/script/wifidhcp.sh
mount --bind /home/yi-hack/script/ethdhcp.sh /home/app/script/ethdhcp.sh

# Remove core files, if any
rm -f $YI_PREFIX/core
rm -f $YI_HACK_PREFIX/bin/core
rm -f $YI_HACK_PREFIX/script/core
rm -f $YI_HACK_PREFIX/www/core
rm -f $YI_HACK_PREFIX/www/cgi-bin/core
rm -f $YI_HACK_PREFIX/core

if [ ! -L /home/yi-hack-v4 ]; then
    ln -s $YI_HACK_PREFIX /home/yi-hack-v4
fi

touch /tmp/httpd.conf

# First boot after the bootloader wrote a new firmware
if [ -f $YI_HACK_PREFIX/.fw_upgrade_in_progress ]; then
    # Restore the settings saved by the Maintenance page
    if [ -d /tmp/sd/.fw_upgrade ]; then
        for F in system.conf camera.conf hostname TZ passwd; do
            [ -f /tmp/sd/.fw_upgrade/$F ] || continue
            cp -f /tmp/sd/.fw_upgrade/$F $YI_HACK_PREFIX/etc/$F && chmod 0644 $YI_HACK_PREFIX/etc/$F
        done
    fi
    # unifi-lite: move the firmware files out of the root of the SD card. The
    # bootloader installs what it finds there: left in place they could be
    # written again (and the settings lost) at a later start.
    if grep -q " /tmp/sd " /proc/mounts; then
        mkdir -p /tmp/sd/unifi-lite/installed
        for F in sys_$MODEL_SUFFIX home_$MODEL_SUFFIX unifi-lite_$MODEL_SUFFIX.txt; do
            [ -f /tmp/sd/$F ] && mv -f /tmp/sd/$F /tmp/sd/unifi-lite/installed/$F
        done
    fi
    sync
    rm -f $YI_HACK_PREFIX/.fw_upgrade_in_progress
    sync
    rm -rf /tmp/sd/.fw_upgrade
fi

$YI_HACK_PREFIX/script/check_conf.sh

# unifi-lite: work on a copy of /etc in memory. Without nsswitch.conf the
# camera asks the DNS server first and never looks in /etc/hosts, so the list
# of blocked cloud hosts below would have no effect.
log "Make /etc writable"
mkdir -p /tmp/etc
cp -a /etc/. /tmp/etc/
echo "hosts: files dns" > /tmp/etc/nsswitch.conf
mount --bind /tmp/etc /etc

# unifi-lite: create a name from the MAC if missing, so that two cameras do
# not show up with the same name in DHCP and ONVIF discovery
if [ ! -s $YI_HACK_PREFIX/etc/hostname ]; then
    MAC=$(cat /sys/class/net/wlan0/address 2>/dev/null | cut -d ':' -f 5,6 | sed 's/://g')
    if [ "$MAC" != "" ]; then
        echo "yi-$MAC" > $YI_HACK_PREFIX/etc/hostname
    else
        echo "yi-hack" > $YI_HACK_PREFIX/etc/hostname
    fi
fi
hostname -F $YI_HACK_PREFIX/etc/hostname

if [[ x$(get_config USERNAME) != "x" ]] ; then
    log "Setting username and password"
    USERNAME=$(get_config USERNAME)
    PASSWORD=$(get_config PASSWORD)
    RTSP_USERPWD=$USERNAME:$PASSWORD@
    ONVIF_USERPWD="user=$USERNAME\npassword=$PASSWORD"
    echo "/onvif::" > /tmp/httpd.conf
    echo "/:$USERNAME:$PASSWORD" >> /tmp/httpd.conf
    chmod 0600 /tmp/httpd.conf
fi

PASSWORD_MD5='$1$$qRPK7m23GJusamGpoGLby/'
if [[ x$(get_config SSH_PASSWORD) != "x" ]] ; then
    log "Setting SSH password"
    SSH_PASSWORD=$(get_config SSH_PASSWORD)
    PASSWORD_MD5="$(echo "${SSH_PASSWORD}" | mkpasswd --method=MD5 --stdin)"
fi
CUR_PASSWORD_MD5=$(awk -F":" '$1 != "" { print $2 } ' $YI_HACK_PREFIX/etc/passwd)
if [[ x$CUR_PASSWORD_MD5 != x$PASSWORD_MD5 ]] ; then
    sed -i 's|^\(root:\)[^:]*:|root:'${PASSWORD_MD5}':|g' "$YI_HACK_PREFIX/etc/passwd"
fi

case $(get_config RTSP_PORT) in
    ''|*[!0-9]*) RTSP_PORT=554 ;;
    *) RTSP_PORT=$(get_config RTSP_PORT) ;;
esac
case $(get_config HTTPD_PORT) in
    ''|*[!0-9]*) HTTPD_PORT=80 ;;
    *) HTTPD_PORT=$(get_config HTTPD_PORT) ;;
esac

log "Starting yi processes" 1
# unifi-lite: the Yi cloud is always off. Cloud hosts are pointed at
# 127.0.0.1, cloud IPs are blocked, and the stock cloud uploaders
# (p2p_tnp, oss, watch_process) and SD recording (mp4record) never start.
# "cloud" itself must still run: it feeds the video buffer and motion
# detection, and talks only to the local fake cloudAPI.
    (
        echo "127.0.0.1    localhost" >> /etc/hosts
        while read -r line
        do
            echo "127.0.0.1    $line" >> /etc/hosts
        done < $YI_HACK_PREFIX/script/blacklist/url

        while read -r line
        do
            route add -host $line reject
        done < $YI_HACK_PREFIX/script/blacklist/ip

        cd /home/app
        killall dispatch
        LD_PRELOAD=/home/yi-hack/lib/ipc_multiplex.so ./dispatch &
        sleep 3
        # Enable time osd
        set_tz_offset -c osd -o on
        LD_LIBRARY_PATH="/home/yi-hack/lib:/lib:/home/lib:/home/ms:/home/app/locallib" ./rmm &
        sleep 4
        # Empty the start of the audio fifo. unifi-lite: give up after 10 s,
        # or the rest of the hack would never start if no audio comes.
        dd if=/tmp/audio_fifo of=/dev/null bs=1 count=8192 &
        DD_PID=$!
        N=0
        while kill -0 $DD_PID 2> /dev/null && [ $N -lt 10 ]; do
            sleep 1
            N=$(($N+1))
        done
        kill $DD_PID 2> /dev/null
        # Trick to start circular buffer filling
        start_buffer
        ./cloud &

        # unifi-lite: sound and baby crying detection are switched off in the
        # camera itself every boot - it keeps its own copy of these settings,
        # possibly set long ago with the Yi app.
        ipc_cmd -b off
        sleep 0.1
        ipc_cmd -B off
        sleep 0.1
    )

log "Yi processes started successfully" 1

if [ -f $YI_HACK_PREFIX/etc/TZ ]; then
    export TZ=`cat $YI_HACK_PREFIX/etc/TZ`
fi

if [[ $(get_config HTTPD) == "yes" ]] ; then
    log "Starting http"
    httpd -p $HTTPD_PORT -h $YI_HACK_PREFIX/www/ -c /tmp/httpd.conf
fi

if [[ $(get_config SSHD) == "yes" ]] ; then
    log "Starting sshd"
    dropbear -R
fi

if [[ $(get_config NTPD) == "yes" ]] ; then
    # unifi-lite: set the clock once, BEFORE the RTSP server starts, so the
    # video timestamps don't jump when NTP corrects the clock mid-stream.
    # Give up after 20 s (no network yet) and let the background ntpd fix it.
    NTP_SERVER=$(get_config NTP_SERVER)
    log "Setting clock from $NTP_SERVER"
    ntpd -n -q -p $NTP_SERVER > /dev/null 2>&1 &
    NTP_PID=$!
    N=0
    while kill -0 $NTP_PID 2> /dev/null && [ $N -lt 20 ]; do
        sleep 1
        N=$(($N+1))
    done
    kill $NTP_PID > /dev/null 2>&1
    log "Starting ntp"
    ntpd -p $NTP_SERVER &
fi

sleep 5

if [[ $RTSP_PORT != "554" ]] ; then
    D_RTSP_PORT=:$RTSP_PORT
fi

if [[ $HTTPD_PORT != "80" ]] ; then
    D_HTTPD_PORT=:$HTTPD_PORT
fi

if [[ $(get_config ONVIF_WM_SNAPSHOT) == "yes" ]] ; then
    WATERMARK="&watermark=yes"
fi

if [[ $(get_config SNAPSHOT) == "no" ]] ; then
    touch /tmp/snapshot.disabled
fi

if [[ $(get_config SNAPSHOT_LOW) == "yes" ]] ; then
    touch /tmp/snapshot.low
fi

if [[ $(get_config RTSP) == "yes" ]] ; then
    log "Starting rtsp"
    $START_STOP_SCRIPT rtsp start
fi

if [[ $(get_config ONVIF) == "yes" ]] ; then
    log "Starting onvif"
    $START_STOP_SCRIPT onvif start

    if [[ $(get_config ONVIF_WSDD) == "yes" ]] ; then
        $START_STOP_SCRIPT wsdd start
    fi
fi

# unifi-lite: time OSD is always on (UniFi Protect recordings show the camera time)
$YI_HACK_PREFIX/script/update_osd_tz.sh

log "Starting crontab"
# unifi-lite: no user crontab; only our own jobs (hourly OSD timezone update
# for daylight saving changes, SD cleanup)
FREE_SPACE=$(get_config FREE_SPACE)
mkdir -p /var/spool/cron/crontabs/
echo "1 * * * * $YI_HACK_PREFIX/script/update_osd_tz.sh" > /var/spool/cron/crontabs/root
if [ "$FREE_SPACE" != "0" ]; then
    echo "0 * * * * sleep 20; $YI_HACK_PREFIX/script/clean_records.sh $FREE_SPACE" >> /var/spool/cron/crontabs/root
fi
/usr/sbin/crond -c /var/spool/cron/crontabs/

unset TZ

log "Starting custom startup.sh"
if [ -f "/tmp/sd/yi-hack/startup.sh" ]; then
    /tmp/sd/yi-hack/startup.sh
fi

log "system.sh completed" 1
