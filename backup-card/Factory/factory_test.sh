#!/bin/sh
#
# unifi-lite: backup of the original firmware of a Yi camera to its SD card.
#
# With Factory/factory_test.sh on the card, the original Yi firmware runs this
# script instead of starting the camera. It only READS the flash. Each
# partition is saved twice and compared, so a bad read is noticed.
#
# Result, in the folder yi-backup on the card:
#   mtdN_NAME.bin        every flash partition
#   restore/sys_y203c    copies under the names the bootloader looks for
#   restore/home_y203c
#   log.txt              what was done
#   DONE.txt or FAILED.txt
#
# KEEP THE BACKUP PRIVATE: it holds the Wi-Fi name and password and the
# camera's own keys.
#
# The original firmware has very few tools: only sh, cat, dd, mkdir, cp and
# sync are needed. md5sum or cmp is used when there.

SD=/tmp/sd
MTD_LIST=/proc/mtd
DEV=/dev
MODEL=y203c

OUT=$SD/yi-backup
if [ -f $OUT/DONE.txt ]; then
    exit 0
fi
mkdir -p $OUT/restore
LOG=$OUT/log.txt
rm -f $OUT/FAILED.txt
echo "Yi backup started" > $LOG
echo "firmware: $(cat /home/homever 2>/dev/null)" >> $LOG
cat $MTD_LIST >> $LOG
sync

# same FILE1 FILE2 -> 0 if equal, 1 if different, 2 if it cannot be checked
same()
{
    A=$(md5sum < $1 2>/dev/null)
    if [ -n "$A" ]; then
        B=$(md5sum < $2 2>/dev/null)
        echo "md5 $A ${1##*/}" >> $LOG
        [ "$A" = "$B" ] && return 0
        return 1
    fi
    cmp $1 $2 > /dev/null 2>&1
    R=$?
    [ $R -gt 1 ] && return 2
    return $R
}

# Read a partition through the first device name that works
save()
{
    for D in $DEV/mtd/$1 $DEV/$1 $DEV/mtdblock/${1#mtd} $DEV/mtdblock${1#mtd} $DEV/block/mtdblock${1#mtd}; do
        [ -e $D ] || continue
        dd if=$D of=$2 bs=65536 2>/dev/null
        [ -s $2 ] && return 0
    done
    return 1
}

ERR=0
COUNT=0
while read -r M SIZE ERASE NAME; do
    case "$M" in
        mtd[0-9]*:) ;;
        *) continue ;;
    esac
    M=${M%:}
    NAME=${NAME#\"}
    NAME=${NAME%\"}
    # Only letters, digits, - and _ in the file name
    case "$NAME" in
        ''|*[!A-Za-z0-9_-]*) F=$OUT/$M.bin ;;
        *) F=$OUT/${M}_$NAME.bin ;;
    esac
    OK=no
    for TRY in 1 2 3; do
        if save $M $F && save $M $OUT/second.tmp; then
            sync
            echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
            same $F $OUT/second.tmp
            R=$?
            [ $R -eq 0 ] && OK=yes
            [ $R -eq 2 ] && OK=unchecked
        fi
        [ "$OK" != "no" ] && break
        echo "$M: two reads were different or failed, try $TRY" >> $LOG
    done
    rm -f $OUT/second.tmp
    echo "$M $NAME size 0x$SIZE: $OK" >> $LOG
    COUNT=$((COUNT + 1))
    [ "$OK" = "no" ] && ERR=1
    case "$NAME" in
        ROOTFS|rootfs) cp $F $OUT/restore/sys_$MODEL || ERR=1; SYS=yes ;;
        HOME|home) cp $F $OUT/restore/home_$MODEL || ERR=1; HOMEP=yes ;;
    esac
    sync
done < $MTD_LIST

[ $COUNT -gt 0 ] || ERR=1
if [ "$SYS" != "yes" ] || [ "$HOMEP" != "yes" ]; then
    echo "system or home partition not found by name" >> $LOG
    ERR=1
fi
ls -l $OUT $OUT/restore >> $LOG 2>&1
if [ $ERR -eq 0 ]; then
    echo "Backup complete. You can unplug the camera." > $OUT/DONE.txt
else
    echo "Backup NOT complete, see log.txt." > $OUT/FAILED.txt
fi
sync
cd /
umount $SD 2>/dev/null
