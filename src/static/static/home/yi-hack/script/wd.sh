#!/bin/sh

CONF_FILE="etc/system.conf"
CAMERA_CONF_FILE="etc/camera.conf"

YI_HACK_PREFIX="/home/yi-hack"
MODEL_SUFFIX=$(cat /home/yi-hack/model_suffix)

START_STOP_SCRIPT=$YI_HACK_PREFIX/script/service.sh

# unifi-lite: every watchdog action (RTSP restart, WiFi reconnect, reboot)
# is logged so dropouts can be matched to a cause. Only actions are logged,
# not healthy checks. The log is on the SD card, or in memory without a card:
# never in /home, which is the camera's own flash.
LOG_MAX_BYTES=65536
. $YI_HACK_PREFIX/script/log_dir.sh
LOG_FILE="$LOG_DIR/wd.log"

COUNTER=0
COUNTER_LIMIT=10
INTERVAL=10
CPU_SAMPLED=no

# WiFi: consecutive failed checks (one check every ~10 s)
WIFI_FAIL=0
WIFI_RECONNECT_AFTER=3      # first reconnect after ~30 s without WiFi
WIFI_RECONNECT_EVERY=6      # then retry every ~60 s
WIFI_REBOOT_AFTER=30        # reboot after ~5 min without WiFi

get_camera_config()
{
    key=$1
    grep -w $1 $YI_HACK_PREFIX/$CAMERA_CONF_FILE | cut -d "=" -f2-
}

get_config()
{
    key=$1
    grep -w $1 $YI_HACK_PREFIX/$CONF_FILE | cut -d "=" -f2-
}

# Write a watchdog message to LOG_FILE
log()
{
    # Keep the log small: when it passes LOG_MAX_BYTES keep the newest half
    if [ -f $LOG_FILE ]; then
        SIZE=$(ls -l $LOG_FILE 2>/dev/null | awk '{print $5}')
        if [ "${SIZE:-0}" -gt $LOG_MAX_BYTES ]; then
            tail -c $(($LOG_MAX_BYTES / 2)) $LOG_FILE > $LOG_FILE.tmp && mv -f $LOG_FILE.tmp $LOG_FILE
        fi
    fi
    echo "$(date +'%Y-%m-%d %H:%M:%S') - $1" >> $LOG_FILE
}

restart_rtsp()
{
    killall -q rRTSPServer
    killall -q h264grabber_l h264grabber_h
    sleep 1
    # A hung server can ignore the normal stop and would keep the port
    killall -q -9 rRTSPServer h264grabber_l h264grabber_h
    $START_STOP_SCRIPT rtsp start
}

# The checks below run every 10 s, so they only use shell builtins and read
# /proc and /sys: a healthy loop starts no new process apart from sleep and
# the nc of the RTSP probe.
# Command substitution forks in ash even for functions, so results are
# returned in variables.

# read_conf FILE KEY -> CONF_VAL
read_conf()
{
    CONF_VAL=""
    while IFS='=' read -r K V || [ -n "$K" ]; do
        if [ "$K" == "$2" ]; then
            CONF_VAL=$V
            return 0
        fi
    done < $1
    return 1
}

# PID_<NAME> for the processes the watchdog looks after ("" = not running)
scan_processes()
{
    PID_RRTSPSERVER=""
    PID_RMM=""
    PID_WSDD=""
    PID_NOTIFY=""
    PID_IPC2FILE=""
    PID_GRAB_L=""
    PID_GRAB_H=""
    for P in /proc/[0-9]*; do
        { read -r C < $P/comm; } 2>/dev/null || continue
        case "$C" in
            rRTSPServer) PID_RRTSPSERVER=${P#/proc/} ;;
            rmm) PID_RMM=${P#/proc/} ;;
            # comm is cut to 15 characters
            wsd_simple_serv) PID_WSDD=${P#/proc/} ;;
            onvif_notify_se) PID_NOTIFY=${P#/proc/} ;;
            ipc2file) PID_IPC2FILE=${P#/proc/} ;;
            h264grabber_l) PID_GRAB_L=${P#/proc/} ;;
            h264grabber_h) PID_GRAB_H=${P#/proc/} ;;
        esac
    done
}

# unifi-lite: ONVIF motion events (onvif_notify_server) and discovery
# (wsd_simple_server) are daemons that nothing restarted when they died.
# Restart after 2 checks in a row (~20 s) without them.
ONVIF_MISSING=0
WSDD_MISSING=0
check_onvif()
{
    read_conf $YI_HACK_PREFIX/$CONF_FILE ONVIF
    [ "$CONF_VAL" == "yes" ] || return 0

    # ipc2file turns the camera's motion messages into the files that
    # onvif_notify_server reads: without it there are no motion events
    if [ -z "$PID_NOTIFY" ] || [ -z "$PID_IPC2FILE" ]; then
        ONVIF_MISSING=$((ONVIF_MISSING+1))
        if [ $ONVIF_MISSING -ge 2 ]; then
            log "onvif_notify_server or ipc2file not running, restarting onvif"
            $START_STOP_SCRIPT onvif stop >/dev/null 2>&1
            sleep 1
            $START_STOP_SCRIPT onvif start >/dev/null 2>&1
            ONVIF_MISSING=0
        fi
    else
        ONVIF_MISSING=0
    fi

    read_conf $YI_HACK_PREFIX/$CONF_FILE ONVIF_WSDD
    [ "$CONF_VAL" == "yes" ] || return 0
    if [ -z "$PID_WSDD" ]; then
        WSDD_MISSING=$((WSDD_MISSING+1))
        if [ $WSDD_MISSING -ge 2 ]; then
            log "wsd_simple_server (ONVIF discovery) not running, restarting"
            rm -f /var/run/wsd_simple_server.pid
            $START_STOP_SCRIPT wsdd start >/dev/null 2>&1
            WSDD_MISSING=0
        fi
    else
        WSDD_MISSING=0
    fi
}

# LISTEN and SOCKET: listening and established TCP sockets on the RTSP port
count_rtsp_sockets()
{
    LISTEN=0
    SOCKET=0
    for F in /proc/net/tcp /proc/net/tcp6; do
        [ -r $F ] || continue
        while read -r SL LOCAL REMOTE STATE REST; do
            case "$LOCAL" in
                *:$RTSP_PORT_HEX)
                    case "$STATE" in
                        0A) LISTEN=$((LISTEN+1)) ;;
                        01) SOCKET=$((SOCKET+1)) ;;
                    esac
                    ;;
            esac
        done < $F
    done
}

# TICKS: CPU time (utime + stime) used so far by process $1, "" if it is gone
proc_ticks()
{
    TICKS=""
    { read -r X X X X X X X X X X X X X U S X < /proc/$1/stat; } 2>/dev/null && TICKS=$((U + S))
}

# Ask the RTSP server for its options, like a client: 0 if it answers.
# The -w of this nc covers only the connection, and a server that hangs still
# accepts connections, so nc is stopped here after 5 s without an answer.
PROBE_FILE=/tmp/wd_probe
probe_rtsp()
{
    : > $PROBE_FILE
    printf "OPTIONS rtsp://127.0.0.1:$RTSP_PORT_NUMBER/ RTSP/1.0\r\nCSeq: 1\r\n\r\n" | nc -w 5 127.0.0.1 $RTSP_PORT_NUMBER > $PROBE_FILE 2>/dev/null &
    NC_PID=$!
    for N in 1 2 3 4 5 6; do
        [ -s $PROBE_FILE ] && break
        kill -0 $NC_PID 2>/dev/null || break
        sleep 1
    done
    kill $NC_PID 2>/dev/null
    wait $NC_PID 2>/dev/null
    [ -s $PROBE_FILE ]
}

check_rtsp()
{
    read_conf $YI_HACK_PREFIX/$CAMERA_CONF_FILE SWITCH_ON
    if [[ "$CONF_VAL" == "yes" ]] ; then
        #  echo "$(date +'%Y-%m-%d %H:%M:%S') - Checking RTSP process..." >> $LOG_FILE
        count_rtsp_sockets
        # CPU: "" if rRTSPServer is not running, otherwise the CPU ticks it
        # used in 1 s (measured only when a client is connected, as before
        # with top -d 1)
        CPU=""
        if [ -n "$PID_RRTSPSERVER" ]; then
            CPU="-"
            if [ $SOCKET -gt 0 ]; then
                proc_ticks $PID_RRTSPSERVER
                T1=$TICKS
                sleep 1
                CPU_SAMPLED=yes
                proc_ticks $PID_RRTSPSERVER
                if [ -n "$T1" ] && [ -n "$TICKS" ]; then
                    CPU=$((TICKS - T1))
                else
                    CPU=""
                fi
            fi
        fi

        # The video of each stream comes from its own h264grabber
        read_conf $YI_HACK_PREFIX/$CONF_FILE RTSP_STREAM
        GRAB_OK=yes
        if [ "$CONF_VAL" != "high" ] && [ -z "$PID_GRAB_L" ]; then
            [ "$CONF_VAL" == "low" ] || [ "$CONF_VAL" == "both" ] && GRAB_OK=no
        fi
        if [ "$CONF_VAL" != "low" ] && [ -z "$PID_GRAB_H" ]; then
            GRAB_OK=no
        fi

        # One restart at most per loop: the first failing check restarts the server
        if [ $LISTEN -eq 0 ]; then
            log "Restarting rtsp process"
            restart_rtsp
            COUNTER=0
        elif [ "$CPU" == "" ] || [ "$GRAB_OK" == "no" ]; then
            log "rRTSPServer or h264grabber not running, restarting..."
            restart_rtsp
            COUNTER=0
        elif ! probe_rtsp; then
            log "RTSP not answering, restarting..."
            restart_rtsp
            COUNTER=0
        elif [ $SOCKET -gt 0 ]; then
            if [ "$CPU" == "0" ]; then
                COUNTER=$((COUNTER+1))
                log "Detected possible locked process ($COUNTER)"
                if [ $COUNTER -ge $COUNTER_LIMIT ]; then
                    log "Restarting rtsp process"
                    restart_rtsp
                    COUNTER=0
                fi
            else
                COUNTER=0
            fi
        fi
    fi
}

check_rmm()
{
    #  echo "$(date +'%Y-%m-%d %H:%M:%S') - Checking rmm process..." >> $LOG_FILE

    # Method 1: process name from /proc (see scan_processes)
    if [ -n "$PID_RMM" ]; then
        # Reset failure counter on successful detection
        if [ -f /tmp/rmm_fail_count ]; then
            rm -f /tmp/rmm_fail_count 2>/dev/null
        fi
        return 0
    fi

    # Method 2: Extended ps as fallback (original method)
    PS_WW=`ps ww | grep rmm | grep -v grep | grep -c ^`
    if [ $PS_WW -gt 0 ]; then
        # Reset failure counter on successful detection  
        rm -f /tmp/rmm_fail_count 2>/dev/null
        return 0
    fi

    # Failure handling with counter to prevent immediate reboots
    log "rmm detection failed"

    # Read current failure count
    if [ -f /tmp/rmm_fail_count ]; then
        FAIL_COUNT=$(cat /tmp/rmm_fail_count)
    else
        FAIL_COUNT=0
    fi

    # Increment failure count
    FAIL_COUNT=$((FAIL_COUNT + 1))
    echo $FAIL_COUNT > /tmp/rmm_fail_count

    log "rmm failure count: $FAIL_COUNT/5"

    # Only reboot after 5 consecutive failures (~50 seconds with 10s interval)
    if [ $FAIL_COUNT -ge 5 ]; then
        log "rmm failed 5 times consecutively, rebooting..."
        sync
        reboot -f
    fi
}

check_wifi()
{
    # Check WiFi connection using multiple methods for compatibility
    # Some camera models (e.g., r37gb) have broken wpa_cli that causes segfaults

    WIFI_CONNECTED=0

    # Method 0: carrier up and a route on wlan0 (an address is configured)
    # means connected for methods 1-3 too; read without starting processes
    CARRIER=""
    { read -r CARRIER < /sys/class/net/wlan0/carrier; } 2>/dev/null
    if [ "$CARRIER" == "1" ]; then
        while read -r IFACE REST; do
            if [ "$IFACE" == "wlan0" ]; then
                WIFI_CONNECTED=1
                break
            fi
        done < /proc/net/route
    fi

    # Method 1: Try wpa_cli if available and working (preferred method)
    # Wrap in timeout to avoid hanging - wpa_cli may block on some models
    if [ $WIFI_CONNECTED -eq 0 ] && [ -x /home/base/tools/wpa_cli ]; then
        # Run wpa_cli with auto-kill after 2 seconds if it hangs
        (sleep 2 && killall -9 wpa_cli 2>/dev/null) &
        KILLER_PID=$!

        WPA_OUTPUT=$(/home/base/tools/wpa_cli -i wlan0 status 2>/dev/null)
        WPA_EXIT=$?

        # Kill the timeout killer if wpa_cli finished
        kill $KILLER_PID 2>/dev/null
        wait $KILLER_PID 2>/dev/null

        # Check if wpa_cli succeeded and returned valid output
        if [ $WPA_EXIT -eq 0 ] && echo "$WPA_OUTPUT" | grep -q "wpa_state=COMPLETED"; then
            WIFI_CONNECTED=1
        fi
    fi

    # Method 2: Fallback - check if interface has IP address (reliable on all models)
    if [ $WIFI_CONNECTED -eq 0 ]; then
        if ifconfig wlan0 2>/dev/null | grep -q "inet addr:"; then
            WIFI_CONNECTED=1
            # Method 3: the address stays after the link drops, so also require carrier
            if [ "$(cat /sys/class/net/wlan0/carrier 2>/dev/null)" == "0" ]; then
                WIFI_CONNECTED=0
            fi
        fi
    fi

    # Handle WiFi disconnection
    # unifi-lite: a single failed check (a roam, a DHCP renew, a busy
    # wpa_cli) used to take wlan0 down at once, cutting every stream, and
    # 6 failed checks (~1 min) rebooted the camera. Now short blips are
    # ignored: reconnect only after WIFI_RECONNECT_AFTER failed checks in a
    # row, and reboot only after WIFI_REBOOT_AFTER (~5 min) without WiFi.
    if [ $WIFI_CONNECTED -eq 0 ]; then
        WIFI_FAIL=$((WIFI_FAIL + 1))

        if [ $WIFI_FAIL -eq 1 ]; then
            log "WiFi check failed, waiting before acting"
        fi

        if [ $WIFI_FAIL -ge $WIFI_REBOOT_AFTER ]; then
            log "WiFi down for $WIFI_FAIL checks, rebooting..."
            sync
            reboot -f
        elif [ $WIFI_FAIL -ge $WIFI_RECONNECT_AFTER ] && [ $(( (WIFI_FAIL - WIFI_RECONNECT_AFTER) % WIFI_RECONNECT_EVERY )) -eq 0 ]; then
            log "WiFi down for $WIFI_FAIL checks, reconnecting wlan0"

            # Try to reconnect
            sleep 2
            ifconfig wlan0 down
            sleep 1
            ifconfig wlan0 up
            sleep 1

            # Try wpa_cli reconfigure if available and working
            if [ -x /home/base/tools/wpa_cli ]; then
                (sleep 2 && killall -9 wpa_cli 2>/dev/null) &
                KILLER_PID=$!
                /home/base/tools/wpa_cli -i wlan0 reconfigure 2>/dev/null
                kill $KILLER_PID 2>/dev/null
                wait $KILLER_PID 2>/dev/null
            fi

            # Run wifidhcp.sh
            sh $YI_HACK_PREFIX/script/wifidhcp.sh
        fi
    else
        # WiFi is connected - reset failure counter
        if [ $WIFI_FAIL -gt 0 ]; then
            log "WiFi OK again after $WIFI_FAIL failed check(s)"
            WIFI_FAIL=0
        fi
    fi
}

if [[ $(get_config RTSP) == "no" ]] ; then
    exit
fi

case $(get_config RTSP_PORT) in
    ''|*[!0-9]*) RTSP_PORT=554 ;;
    *) RTSP_PORT=$(get_config RTSP_PORT) ;;
esac

if [ ! -z $RTSP_PORT ]; then
    RTSP_PORT_NUMBER=$RTSP_PORT
fi
# Local port as in /proc/net/tcp (4 hex digits, upper case)
RTSP_PORT_HEX=$(printf "%04X" $RTSP_PORT_NUMBER)

# Only one watchdog: a second one would restart the same programs twice.
# (service.sh starts it 30 s after the RTSP server, so two can be waiting.)
WD_PID_FILE=/tmp/wd.pid
C=""
{ read -r P < $WD_PID_FILE && read -r C < /proc/$P/comm; } 2>/dev/null
if [ "$C" == "wd.sh" ] && [ "$P" != "$$" ]; then
    exit
fi
echo $$ > $WD_PID_FILE

log "Starting RTSP watchdog..."

while true
do
    scan_processes
    CPU_SAMPLED=no
    check_rtsp
    check_rmm
    check_wifi
    check_onvif

    [ -d /sys/class/net/eth0 ] && echo 1500 > /sys/class/net/eth0/mtu
    [ -d /sys/class/net/wlan0 ] && echo 1500 > /sys/class/net/wlan0/mtu

    if [ $COUNTER -eq 0 ]; then
        sleep $INTERVAL
    elif [ "$CPU_SAMPLED" != "yes" ]; then
        # Checking a possibly locked rRTSPServer: loop again soon, but not
        # without a pause. top used to take this time; the CPU sample takes
        # it while a client is connected, this covers the loops without one.
        sleep 1
    fi
done
