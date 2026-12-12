#!/bin/sh

. /opt/muos/script/var/config.sh

DRASTIC_DIR=$(dirname "$0")
DRASTIC_LIB="$DRASTIC_DIR/libs"

DRASTIC_VARIANT=$(GET_VAR "device" "board/drastic_lib")
[ -z "$DRASTIC_VARIANT" ] || DRASTIC_LIB="$DRASTIC_LIB/$DRASTIC_VARIANT"

export LD_LIBRARY_PATH=$DRASTIC_LIB:$LD_LIBRARY_PATH

cd "$DRASTIC_DIR" || exit 1
./drastic "$1"

U_DATA="/userdata"
[ -d "$U_DATA" ] && rm -rf "$U_DATA"
