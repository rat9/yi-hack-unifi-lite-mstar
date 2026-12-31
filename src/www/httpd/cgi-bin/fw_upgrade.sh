#!/bin/sh

# unifi-lite: firmware update from the SD card only. The online upgrade of
# upstream downloaded roleoroleo's official release from GitHub, which would
# replace this fork, so it is removed.
# To update: upload the .tgz on the Maintenance page. fw_upload.sh saves it as
# <model>_x.x.x.tgz in the root of the SD card; this script checks it, puts
# the two images where the bootloader finds them and restarts the camera.
# The current configuration is kept (system.sh restores it).

export PATH=$PATH:/home/base/tools:/home/yi-hack/bin:/home/yi-hack/sbin
export LD_LIBRARY_PATH=$LD_LIBRARY_PATH:/home/lib:/home/yi-hack/lib

YI_HACK_PREFIX="/home/yi-hack"

. $YI_HACK_PREFIX/www/cgi-bin/validate.sh
. $YI_HACK_PREFIX/www/cgi-bin/fw_common.sh

if ! $(validateQueryString $QUERY_STRING); then
    printf "Content-type: application/json\r\n\r\n"
    printf "{\n"
    printf "\"%s\":\"%s\"\\n" "error" "true"
    printf "}"
    exit
fi

NAME="$(echo $QUERY_STRING | cut -d'=' -f1)"
VAL="$(echo $QUERY_STRING | cut -d'=' -f2)"

if [ "$NAME" != "get" ] ; then
    exit
fi

FW_VERSION=`cat $YI_HACK_PREFIX/version`

if [ "$VAL" == "info" ] ; then
    printf "Content-type: application/json\r\n\r\n"

    if [ -f /tmp/sd/$FW_FILE ]; then
        LOCAL_FW="true"
    else
        LOCAL_FW="false"
    fi

    printf "{\n"
    printf "\"%s\":\"%s\",\n" "error" "false"
    printf "\"%s\":\"%s\",\n" "fw_version"      "$FW_VERSION"
    printf "\"%s\":\"%s\",\n" "fw_file"         "$FW_FILE"
    printf "\"%s\":%s\n" "local_fw"             "$LOCAL_FW"
    printf "}"

elif [ "$VAL" == "upgrade" ] ; then

    if [ ! -f /tmp/sd/$FW_FILE ]; then
        printf "Content-type: text/html\r\n\r\n"
        printf "No $FW_FILE found on the SD card."
        exit
    fi

    FREE_SD=$(df | grep -m1 '/tmp/sd' | grep mmc | awk '{print $4}')
    if [ -z "$FREE_SD" ]; then
        printf "Content-type: text/html\r\n\r\n"
        printf "No SD detected."
        exit
    fi

    if [ $FREE_SD -lt 100000 ]; then
        printf "Content-type: text/html\r\n\r\n"
        printf "No space left on SD."
        exit
    fi

    NEW=/tmp/sd/.fw_new
    fail()
    {
        rm -rf $NEW
        printf "Content-type: text/html\r\n\r\n"
        printf "%s" "Not installed, nothing was changed: $1."
        exit
    }

    rm -rf $NEW
    mkdir -p $NEW
    tar xzf /tmp/sd/$FW_FILE -C $NEW sys_$MODEL_SUFFIX home_$MODEL_SUFFIX $MANIFEST 2>/dev/null || fail "the firmware file is not complete"
    [ "$(manifest_get $NEW/$MANIFEST model)" == "$MODEL_SUFFIX" ] || fail "the firmware is for another model"

    # Read the images back from the SD card itself, not from memory
    sync
    echo 3 > /proc/sys/vm/drop_caches
    check_images $NEW $NEW/$MANIFEST || fail "$FW_ERROR"

    # Backup configuration
    rm -rf /tmp/sd/.fw_upgrade
    mkdir -p /tmp/sd/.fw_upgrade
    for F in system.conf camera.conf hostname TZ passwd; do
        if [ -f $YI_HACK_PREFIX/etc/$F ]; then
            cp -f $YI_HACK_PREFIX/etc/$F /tmp/sd/.fw_upgrade/ || fail "the settings could not be saved to the SD card"
        fi
    done
    sync

    mv -f $NEW/$MANIFEST $NEW/sys_$MODEL_SUFFIX $NEW/home_$MODEL_SUFFIX /tmp/sd/
    if [ $? -ne 0 ]; then
        rm -f /tmp/sd/sys_$MODEL_SUFFIX /tmp/sd/home_$MODEL_SUFFIX
        fail "the images could not be written to the SD card"
    fi
    rm -rf $NEW
    rm -f /tmp/sd/$FW_FILE

    # Report the status to the caller
    printf "Content-type: text/html\r\n\r\n"
    printf "Firmware checked, rebooting and installing. Do not unplug the camera for 5 minutes."

    sync
    sync
    sync
    # Kill httpd otherwise reboot command truncates the TCP session
    killall httpd
    sleep 1
    reboot -f
fi
