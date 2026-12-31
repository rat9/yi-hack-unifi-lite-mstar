#!/bin/sh

# unifi-lite: firmware packages of the flash based cameras.
# <model>_x.x.x.tgz holds three files:
#   sys_<model>              system image, written to flash by the bootloader
#   home_<model>             home image (the hack), same
#   unifi-lite_<model>.txt   model, version and the MD5 of both images
# A wrong or damaged image in flash can leave the camera without a way to
# start, so everything is checked before the images reach the SD card root,
# where the bootloader looks for them at the next start.

YI_HACK_PREFIX="/home/yi-hack"
MODEL_SUFFIX=$(cat $YI_HACK_PREFIX/model_suffix)
MANIFEST=unifi-lite_$MODEL_SUFFIX.txt
FW_FILE=${MODEL_SUFFIX}_x.x.x.tgz

# Size of the flash partitions, in bytes
SYS_MAX=1966080
HOME_MAX=12779520

# manifest_get FILE KEY
manifest_get()
{
    grep -m1 "^$2=" $1 2>/dev/null | cut -d '=' -f2-
}

file_size()
{
    ls -l $1 2>/dev/null | awk '{print $5}'
}

# check_images DIR MANIFEST_FILE -> 0 if both images are complete.
# Else FW_ERROR says why not.
check_images()
{
    FW_ERROR=""
    for T in sys home; do
        F=$1/${T}_$MODEL_SUFFIX
        if [ ! -s $F ]; then
            FW_ERROR="${T}_$MODEL_SUFFIX is missing"
            return 1
        fi
        MAX=$HOME_MAX
        [ "$T" == "sys" ] && MAX=$SYS_MAX
        if [ "$(file_size $F)" -gt $MAX ]; then
            FW_ERROR="${T}_$MODEL_SUFFIX is too big for the flash"
            return 1
        fi
        WANT=$(manifest_get $2 ${T}_md5)
        HAVE=$(md5sum $F | cut -d ' ' -f1)
        if [ -z "$WANT" ] || [ "$WANT" != "$HAVE" ]; then
            FW_ERROR="${T}_$MODEL_SUFFIX is damaged"
            return 1
        fi
    done
    return 0
}
