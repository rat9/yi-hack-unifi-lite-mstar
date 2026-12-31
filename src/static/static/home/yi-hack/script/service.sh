#!/bin/sh

CONF_FILE="etc/system.conf"

YI_HACK_PREFIX="/home/yi-hack"

YI_HACK_VER=$(cat /home/yi-hack/version)
MODEL_SUFFIX=$(cat /home/yi-hack/model_suffix)
# The serial number is in the shared memory file of the Yi programs
SERIAL_NUMBER=$(dd status=none bs=1 count=20 skip=661 if=/tmp/mmap.info | tr '\0' '0' | cut -c1-20)
HW_ID=${SERIAL_NUMBER:0:4}

get_config()
{
    key=$1
    grep -w $1 $YI_HACK_PREFIX/$CONF_FILE | cut -d "=" -f2-
}

init_config()
{
    if [[ x$(get_config USERNAME) != "x" ]] ; then
        USERNAME=$(get_config USERNAME)
        PASSWORD=$(get_config PASSWORD)
        ONVIF_USERPWD="user=$USERNAME\npassword=$PASSWORD"
        RTSP_USERPWD=$USERNAME:$PASSWORD@
    fi

    case $(get_config RTSP_PORT) in
        ''|*[!0-9]*) RTSP_PORT=554 ;;
        *) RTSP_PORT=$(get_config RTSP_PORT) ;;
    esac
    case $(get_config HTTPD_PORT) in
        ''|*[!0-9]*) HTTPD_PORT=80 ;;
        *) HTTPD_PORT=$(get_config HTTPD_PORT) ;;
    esac

    if [[ $RTSP_PORT != "554" ]] ; then
        D_RTSP_PORT=:$RTSP_PORT
    fi

    if [[ $HTTPD_PORT != "80" ]] ; then
        D_HTTPD_PORT=:$HTTPD_PORT
    fi

    # unifi-lite: only the standard rRTSPServer, video only (no audio)
    RTSP_DAEMON="rRTSPServer"
    if [[ $(get_config RTSP) == "yes" ]] ; then
        RTSP_AUDIO="no"
        ONVIF_AUDIO_ENCODER="audio_encoder=none"
        RTSP_AUDIO_OPTION="-a no"
        if [ ! -z $RTSP_PORT ]; then
            P_RTSP_PORT="-p "$RTSP_PORT
        fi
        if [ ! -z $USERNAME ]; then
            RTSP_USER="-u "$USERNAME
        fi
        if [ ! -z $PASSWORD ]; then
            RTSP_PASSWORD="-w "$PASSWORD
        fi

        RTSP_RES=$(get_config RTSP_STREAM)
    fi

    ONVIF_NETIF="wlan0"
    # unifi-lite: no audio back channel (speaker removed)
    ONVIF_AUDIO_BC="none"
    ONVIF_AUDIO_DECODER="audio_decoder=$ONVIF_AUDIO_BC"
    if [[ $(get_config ONVIF_ENABLE_MEDIA2) == "yes" ]] ; then
        ONVIF_ENABLE_MEDIA2=1
    else
        ONVIF_ENABLE_MEDIA2=0
    fi
    if [[ $(get_config ONVIF_ENABLE_IMAGING) == "yes" ]] ; then
        ONVIF_ENABLE_IMAGING=1
    else
        ONVIF_ENABLE_IMAGING=0
    fi
    if [[ $(get_config ONVIF_EMPTY_IF_UNKNOWN) == "yes" ]] ; then
        ONVIF_EMPTY_IF_UNKNOWN=1
    else
        ONVIF_EMPTY_IF_UNKNOWN=0
    fi
    if [[ $(get_config ONVIF_FAULT_IF_UNKNOWN) == "yes" ]] ; then
        ONVIF_FAULT_IF_UNKNOWN=1
    else
        ONVIF_FAULT_IF_UNKNOWN=0
    fi
    if [[ $(get_config ONVIF_FAULT_IF_SET) == "yes" ]] ; then
        ONVIF_FAULT_IF_SET=1
    else
        ONVIF_FAULT_IF_SET=0
    fi
    if [[ $(get_config ONVIF_SYNOLOGY_NVR) == "yes" ]] ; then
        ONVIF_SYNOLOGY_NVR=1
    else
        ONVIF_SYNOLOGY_NVR=0
    fi
}

start_rtsp()
{
    # If "null" use default

    if [ "$1" == "low" ] || [ "$1" == "high" ] || [ "$1" == "both" ]; then
        RTSP_RES=$1
    fi
    if [ "$RTSP_RES" != "low" ] && [ "$RTSP_RES" != "high" ] && [ "$RTSP_RES" != "both" ]; then
        RTSP_RES="high"
    fi

    # On the MStar cameras h264grabber copies the video from the camera's frame
    # buffer to a fifo, one process per stream, and rRTSPServer reads the fifo.
    if [ "$RTSP_RES" == "low" ] || [ "$RTSP_RES" == "both" ]; then
        h264grabber_l -m $MODEL_SUFFIX -r low -f &
        CODECS="-c h264"
    fi
    if [ "$RTSP_RES" == "high" ] || [ "$RTSP_RES" == "both" ]; then
        h264grabber_h -m $MODEL_SUFFIX -r high -f &
        CODECS="$CODECS -C h264"
    fi
    $RTSP_DAEMON -r $RTSP_RES $CODECS $RTSP_AUDIO_OPTION $P_RTSP_PORT $RTSP_USER $RTSP_PASSWORD > /dev/null &

    WD_COUNT=$(ps | grep wd.sh | grep -v grep | grep -c ^)
    if [ $WD_COUNT -eq 0 ]; then
        (sleep 30; $YI_HACK_PREFIX/script/wd.sh >/dev/null) &
    fi
}

stop_rtsp()
{
    killall wd.sh
    killall $RTSP_DAEMON
    killall h264grabber_l h264grabber_h
}

start_onvif()
{
    # If "null" use default
    # unifi-lite: ONVIF snapshots are always low-res without watermark
    # (a software-decoded snapshot steals CPU from the video stream)

    if [[ "$1" == "null" ]]; then
        ONVIF_PROFILE=$(get_config ONVIF_PROFILE)
    elif [[ "$1" == "low" ]] || [[ "$1" == "high" ]] || [[ "$1" == "both" ]]; then
        ONVIF_PROFILE=$1
    fi
    if [[ $ONVIF_PROFILE == "high" ]]; then
        ONVIF_PROFILE_0="name=Profile_0\nwidth=1920\nheight=1080\nurl=rtsp://$RTSP_USERPWD%s$D_RTSP_PORT/ch0_0.h264\nsnapurl=http://$RTSP_USERPWD%s$D_HTTPD_PORT/cgi-bin/snapshot.sh?res=low\ntype=H264\nframerate=20\nbitrate=2000\n$ONVIF_AUDIO_ENCODER\n$ONVIF_AUDIO_DECODER"
    fi
    if [[ $ONVIF_PROFILE == "low" ]]; then
        ONVIF_PROFILE_1="name=Profile_1\nwidth=640\nheight=360\nurl=rtsp://$RTSP_USERPWD%s$D_RTSP_PORT/ch0_1.h264\nsnapurl=http://$RTSP_USERPWD%s$D_HTTPD_PORT/cgi-bin/snapshot.sh?res=low\ntype=H264\nframerate=20\nbitrate=500\n$ONVIF_AUDIO_ENCODER\n$ONVIF_AUDIO_DECODER"
    fi
    if [[ $ONVIF_PROFILE == "both" ]]; then
        ONVIF_PROFILE_0="name=Profile_0\nwidth=1920\nheight=1080\nurl=rtsp://$RTSP_USERPWD%s$D_RTSP_PORT/ch0_0.h264\nsnapurl=http://$RTSP_USERPWD%s$D_HTTPD_PORT/cgi-bin/snapshot.sh?res=low\ntype=H264\nframerate=20\nbitrate=2000\n$ONVIF_AUDIO_ENCODER\n$ONVIF_AUDIO_DECODER"
        ONVIF_PROFILE_1="name=Profile_1\nwidth=640\nheight=360\nurl=rtsp://$RTSP_USERPWD%s$D_RTSP_PORT/ch0_1.h264\nsnapurl=http://$RTSP_USERPWD%s$D_HTTPD_PORT/cgi-bin/snapshot.sh?res=low\ntype=H264\nframerate=20\nbitrate=500\n$ONVIF_AUDIO_ENCODER\n$ONVIF_AUDIO_DECODER"
    fi

    ONVIF_SRVD_CONF="/tmp/onvif_simple_server.conf"

    echo "model=Yi Hack" > $ONVIF_SRVD_CONF
    echo "manufacturer=Yi" >> $ONVIF_SRVD_CONF
    echo "firmware_ver=$YI_HACK_VER" >> $ONVIF_SRVD_CONF
    echo "hardware_id=$HW_ID" >> $ONVIF_SRVD_CONF
    echo "serial_num=$SERIAL_NUMBER" >> $ONVIF_SRVD_CONF
    echo "ifs=$ONVIF_NETIF" >> $ONVIF_SRVD_CONF
    echo "port=$HTTPD_PORT" >> $ONVIF_SRVD_CONF
    echo "scope=onvif://www.onvif.org/Profile/Streaming" >> $ONVIF_SRVD_CONF
    echo "scope=onvif://www.onvif.org/Profile/T" >> $ONVIF_SRVD_CONF
    echo "scope=onvif://www.onvif.org/hardware" >> $ONVIF_SRVD_CONF
    echo "scope=onvif://www.onvif.org/name" >> $ONVIF_SRVD_CONF
    echo "adv_enable_media2=$ONVIF_ENABLE_MEDIA2" >> $ONVIF_SRVD_CONF
    echo "adv_enable_imaging=$ONVIF_ENABLE_IMAGING" >> $ONVIF_SRVD_CONF
    echo "adv_empty_if_unknown=$ONVIF_EMPTY_IF_UNKNOWN" >> $ONVIF_SRVD_CONF
    echo "adv_fault_if_unknown=$ONVIF_FAULT_IF_UNKNOWN" >> $ONVIF_SRVD_CONF
    echo "adv_fault_if_set=$ONVIF_FAULT_IF_SET" >> $ONVIF_SRVD_CONF
    echo "adv_synology_nvr=$ONVIF_SYNOLOGY_NVR" >> $ONVIF_SRVD_CONF
    echo "" >> $ONVIF_SRVD_CONF
    if [ ! -z $ONVIF_USERPWD ]; then
        echo -e $ONVIF_USERPWD >> $ONVIF_SRVD_CONF
        echo "" >> $ONVIF_SRVD_CONF
    fi
    if [ ! -z $ONVIF_PROFILE_0 ]; then
        echo "#Profile 0" >> $ONVIF_SRVD_CONF
        echo -e $ONVIF_PROFILE_0 >> $ONVIF_SRVD_CONF
        echo "" >> $ONVIF_SRVD_CONF
    fi
    if [ ! -z $ONVIF_PROFILE_1 ]; then
        echo "#Profile 1" >> $ONVIF_SRVD_CONF
        echo -e $ONVIF_PROFILE_1 >> $ONVIF_SRVD_CONF
        echo "" >> $ONVIF_SRVD_CONF
    fi

    echo "#EVENT" >> $ONVIF_SRVD_CONF
    echo "events=3" >> $ONVIF_SRVD_CONF
    echo "#Event 0" >> $ONVIF_SRVD_CONF
    echo "topic=tns1:VideoSource/MotionAlarm" >> $ONVIF_SRVD_CONF
    echo "source_name=Source" >> $ONVIF_SRVD_CONF
    echo "source_type=tt:ReferenceToken" >> $ONVIF_SRVD_CONF
    echo "source_value=VideoSourceToken" >> $ONVIF_SRVD_CONF
    echo "input_file=/tmp/onvif_notify_server/motion_alarm" >> $ONVIF_SRVD_CONF
    # unifi-lite: only plain motion is sent to UniFi Protect. The AI events
    # (human, vehicle, animal, baby crying) need a Yi plan and sound detection
    # is off, so those topics could never fire.

    chmod 0600 $ONVIF_SRVD_CONF
    # unifi-lite: after a crash the old files stay behind, and with them both
    # programs refuse to start again ("already running", shared memory exists)
    if [ $(ps_program ipc2file) == "stopped" ]; then
        rm -f /var/run/ipc2file.pid
        ipc2file
    fi
    mkdir -p /tmp/onvif_notify_server
    if [ $(ps_program onvif_notify_server) == "stopped" ]; then
        rm -f /var/run/onvif_notify_server.pid /dev/shm/onvif_subscription /dev/shm/sem.sub_mem_lock
    fi
    onvif_notify_server --conf_file $ONVIF_SRVD_CONF
}

stop_onvif()
{
    killall onvif_notify_server
    killall ipc2file
    killall onvif_simple_server
}

start_wsdd()
{
    wsd_simple_server --pid_file /var/run/wsd_simple_server.pid --if_name $ONVIF_NETIF --xaddr "http://%s$D_HTTPD_PORT/onvif/device_service" -m `hostname` -n Yi
}

stop_wsdd()
{
    killall wsd_simple_server
}

ps_program()
{
    PS_PROGRAM=$(ps | grep $1 | grep -v grep | grep -c ^)
    if [ $PS_PROGRAM -gt 0 ]; then
        echo "started"
    else
        echo "stopped"
    fi
}

NAME="null"
ACTION="null"
PARAM1="null"
PARAM2="null"
RES=""

if [ $# -lt 2 ]; then
    exit
fi

NAME=$1
ACTION=$2
if [ $# -eq 3 ]; then
    PARAM1=$3
fi
if [ $# -eq 4 ]; then
    PARAM2=$4
fi

init_config

if [ "$ACTION" == "start" ] ; then
    if [ "$NAME" == "rtsp" ]; then
        start_rtsp $PARAM1 $PARAM2
    elif [ "$NAME" == "onvif" ]; then
        start_onvif $PARAM1 $PARAM2
    elif [ "$NAME" == "wsdd" ]; then
        start_wsdd
    elif [ "$NAME" == "all" ]; then
        start_rtsp
        start_onvif
        start_wsdd
    fi
elif [ "$ACTION" == "stop" ] ; then
    if [ "$NAME" == "rtsp" ]; then
        stop_rtsp
    elif [ "$NAME" == "onvif" ]; then
        stop_onvif
    elif [ "$NAME" == "wsdd" ]; then
        stop_wsdd
    elif [ "$NAME" == "all" ]; then
        stop_rtsp
        stop_onvif
        stop_wsdd
    fi
elif [ "$ACTION" == "status" ] ; then
    if [ "$NAME" == "rtsp" ]; then
        RES=$(ps_program rRTSPServer)
    elif [ "$NAME" == "onvif" ]; then
        RES=$(ps_program onvif_notify_server)
    elif [ "$NAME" == "wsdd" ]; then
        RES=$(ps_program wsd_simple_server)
    elif [ "$NAME" == "all" ]; then
        RES=$(ps_program rRTSPServer)
    fi
fi

if [ ! -z $RES ]; then
    echo $RES
fi
