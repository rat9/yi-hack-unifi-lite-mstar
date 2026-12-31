#!/bin/sh

YI_HACK_PREFIX="/home/yi-hack"

get_conf_type()
{
    CONF="$(echo $QUERY_STRING | cut -d'=' -f1)"
    VAL="$(echo $QUERY_STRING | cut -d'=' -f2)"
    if [ $CONF == "conf" ] ; then
        echo $VAL
    fi
}

. $YI_HACK_PREFIX/www/cgi-bin/validate.sh
. $YI_HACK_PREFIX/www/cgi-bin/json_flat.sh

if ! $(validateQueryString $QUERY_STRING); then
    printf "Content-type: application/json\r\n\r\n"
    printf "{\n"
    printf "\"%s\":\"%s\"\\n" "error" "true"
    printf "}"
    exit
fi

CONF_TYPE="$(get_conf_type)"
if ! $(validateConfType $CONF_TYPE); then
    printf "Content-type: application/json\r\n\r\n"
    printf "{\n"
    printf "\"%s\":\"%s\"\\n" "error" "true"
    printf "}"
    exit
fi
CONF_FILE="$YI_HACK_PREFIX/etc/$CONF_TYPE.conf"

read -r POST_DATA
# Validate and read the json in one go
if ! ROWS=$(json_flat "$POST_DATA"); then
    printf "Content-type: application/json\r\n\r\n"
    printf "{\n"
    printf "\"%s\":\"%s\"\\n" "error" "true"
    printf "}"
    exit
fi
set -f
IFS=$(echo -en "\n\b")
NL="
"
# Settings for the config file are collected here and written in one pass
CONF_ROWS=""
for ROW in $ROWS; do
    KEY=${ROW%%=*}
    VALUE=${ROW#*=}
    VALUE=${VALUE%\"}
    if [ "$KEY" == "HOSTNAME" ] ; then
        if [ -z "$VALUE" ] ; then
            # Use 2 last MAC address numbers to set a different hostname
            MAC=$(cat /sys/class/net/wlan0/address|cut -d ':' -f 5,6|sed 's/://g')
            if [ "$MAC" != "" ]; then
                hostname yi-$MAC
            else
                hostname yi-hack
            fi
            hostname > $YI_HACK_PREFIX/etc/hostname
        else
            hostname "$VALUE"
            echo "$VALUE" > $YI_HACK_PREFIX/etc/hostname
        fi
    elif [ "$KEY" == "TIMEZONE" ] ; then
        echo "$VALUE" > $YI_HACK_PREFIX/etc/TZ
    else
        CONF_ROWS="$CONF_ROWS$KEY=$VALUE$NL"
    fi

done

ERROR=false
if [ -n "$CONF_ROWS" ]; then
    # Only settings already in the file are changed, like before
    if printf '%s' "$CONF_ROWS" | awk '
        FILENAME == "-" || FILENAME == "" { i = index($0, "="); v[substr($0, 1, i - 1)] = substr($0, i + 1); next }
        match($0, /^[A-Za-z0-9_]+[ \t]*=[ \t]*/) {
            h = substr($0, 1, RLENGTH); k = h; sub(/[ \t]*=[ \t]*$/, "", k)
            if (k in v) { print h v[k]; next }
        }
        { print }' - $CONF_FILE > $CONF_FILE.new && [ -s $CONF_FILE.new ]; then
        mv -f $CONF_FILE.new $CONF_FILE || ERROR=true
    else
        rm -f $CONF_FILE.new
        ERROR=true
    fi
fi

# Yeah, it's pretty ugly.

printf "Content-type: application/json\r\n\r\n"

printf "{\n"
printf "\"%s\":\"%s\"\\n" "error" "$ERROR"
printf "}"
