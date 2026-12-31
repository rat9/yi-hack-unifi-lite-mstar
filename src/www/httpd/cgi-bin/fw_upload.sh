#!/bin/sh

# unifi-lite: receive a firmware .tgz uploaded from the Maintenance page.
# The browser sends the file as the raw POST body (not multipart), so it is
# written straight to the SD card. The file is checked (valid tgz, made for
# this camera model) and saved as /tmp/sd/<model>_x.x.x.tgz, where
# fw_upgrade.sh?get=upgrade installs it.

export PATH=$PATH:/home/base/tools:/home/yi-hack/bin:/home/yi-hack/sbin

. /home/yi-hack/www/cgi-bin/fw_common.sh

UPLOAD=/tmp/sd/.fw_upload.tgz
CHECKDIR=/tmp/sd/.fw_upload_check
TARGET=/tmp/sd/$FW_FILE

reply()
{
    printf "Content-type: application/json\r\n\r\n"
    printf "{\"error\":\"%s\",\"message\":\"%s\"}" "$1" "$2"
    rm -rf $CHECKDIR
    exit
}

if [ "$REQUEST_METHOD" != "POST" ]; then
    reply true "POST required"
fi

if [ -z "$CONTENT_LENGTH" ] || [ "$CONTENT_LENGTH" -lt 100000 ] || [ "$CONTENT_LENGTH" -gt 50000000 ]; then
    # Drain the body so the browser gets the answer
    cat > /dev/null
    reply true "Wrong file size: this does not look like a firmware file."
fi

FREE_SD=$(df | grep -m1 '/tmp/sd' | grep mmc | awk '{print $4}')
if [ -z "$FREE_SD" ]; then
    cat > /dev/null
    reply true "No SD card detected."
fi
NEEDED_KB=$((CONTENT_LENGTH / 1024 * 3 + 20000))
if [ "$FREE_SD" -lt "$NEEDED_KB" ]; then
    cat > /dev/null
    reply true "Not enough free space on the SD card."
fi

rm -f $UPLOAD $TARGET
rm -rf $CHECKDIR
cat > $UPLOAD
sync

SIZE=$(file_size $UPLOAD)
if [ "$SIZE" != "$CONTENT_LENGTH" ]; then
    rm -f $UPLOAD
    reply true "Upload incomplete ($SIZE of $CONTENT_LENGTH bytes). Try again."
fi

# Check it is a valid archive made for this model
mkdir -p $CHECKDIR
if ! TAR_ERR=$(tar xzf $UPLOAD -C $CHECKDIR $MANIFEST 2>&1); then
    rm -f $UPLOAD
    TAR_ERR=$(echo "$TAR_ERR" | sed -n '1{s/["\\]//g;p}')
    reply true "Not a valid firmware file (expected a UniFi-Lite $MODEL_SUFFIX .tgz). tar: $TAR_ERR"
fi
FILE_MODEL=$(manifest_get $CHECKDIR/$MANIFEST model)
FILE_VERSION=$(manifest_get $CHECKDIR/$MANIFEST version)
if [ "$FILE_MODEL" != "$MODEL_SUFFIX" ]; then
    rm -f $UPLOAD
    reply true "This firmware is for model '$FILE_MODEL', but this camera is '$MODEL_SUFFIX'."
fi

mv -f $UPLOAD $TARGET
sync
reply false "Firmware $FILE_VERSION uploaded and checked."
