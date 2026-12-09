#!/usr/bin/env bash
# flash.sh: upload a controllers firmware and write its settings
# use: ./flash.sh NUMBER [PORT]   like ./flash.sh 1 COM13
# settings come from controller_info.csv and host_info.csv here
# what it built goes in out/controller_N

set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
# the controllers firmware project
FIRMWARE="$HERE/../controller"
NUMBER="$1"
PORT="${2:-COM13}"

# tools from platformio
PIO="$USERPROFILE/.platformio/penv/Scripts/pio.exe"
PY="$USERPROFILE/.platformio/penv/Scripts/python.exe"
ESPTOOL="$USERPROFILE/.platformio/packages/tool-esptoolpy/esptool.py"
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1

# where nvs is in flash and its size
NVS_START=0x9000
NVS_SIZE=0x5000

say() { echo "flash.sh: $*"; }
stop() { echo "flash.sh: STOPPED: $*"; exit 1; }

# 1. read the csvs

if [ -z "$NUMBER" ]; then stop "say which controller, e.g. ./flash.sh 1"; fi
ROW=$(awk -F, -v n="$NUMBER" 'NR > 1 && $1 == n' "$HERE/controller_info.csv")
if [ -z "$ROW" ]; then stop "controller $NUMBER has no row in controller_info.csv, add it first"; fi
CSV_MAC=$(echo "$ROW" | cut -d, -f3)
CENTER_X=$(echo "$ROW" | cut -d, -f4)
CENTER_Y=$(echo "$ROW" | cut -d, -f5)
CONSOLE_MAC=$(awk -F, 'NR == 2 { print $3 }' "$HERE/host_info.csv")
# empty centre is 0 so it gets measured at power on
CENTER_X=${CENTER_X:-0}
CENTER_Y=${CENTER_Y:-0}
say "controller $NUMBER: centre $CENTER_X / $CENTER_Y, console $CONSOLE_MAC"

# 2. check the chip is this controller

CHIP_MAC=$("$PY" "$ESPTOOL" --port "$PORT" read-mac 2>/dev/null | awk '/BASE MAC/ { print toupper($3); exit }')
if [ -z "$CHIP_MAC" ]; then stop "no chip answered on $PORT"; fi
say "chip on $PORT is $CHIP_MAC"
if [ -z "$CSV_MAC" ]; then
    # new controller so put its mac in the csv
    say "row $NUMBER has no mac yet: writing $CHIP_MAC into controller_info.csv"
    awk -F, -v OFS=, -v n="$NUMBER" -v m="$CHIP_MAC" 'NR > 1 && $1 == n { $3 = m } { print }' \
        "$HERE/controller_info.csv" > "$HERE/controller_info.csv.new"
    mv "$HERE/controller_info.csv.new" "$HERE/controller_info.csv"
    CSV_MAC="$CHIP_MAC"
elif [ "$(echo "$CSV_MAC" | tr a-z A-Z)" != "$CHIP_MAC" ]; then
    stop "row $NUMBER says $CSV_MAC but the chip is $CHIP_MAC: wrong controller plugged in?"
fi

# 3. build the settings image

WORK="$HERE/out/controller_$NUMBER"
mkdir -p "$WORK"
{
    echo "key,type,encoding,value"
    echo "controller,namespace,,"
    echo "number,data,u8,$NUMBER"
    echo "center_x,data,i16,$CENTER_X"
    echo "center_y,data,i16,$CENTER_Y"
    # hex2bin makes the mac 6 raw bytes
    echo "console_mac,data,hex2bin,$(echo "$CONSOLE_MAC" | tr -d ':')"
    echo "self_mac,data,hex2bin,$(echo "$CSV_MAC" | tr -d ':')"
} > "$WORK/nvs.csv"
"$PY" -m esp_idf_nvs_partition_gen generate "$WORK/nvs.csv" "$WORK/nvs.bin" $NVS_SIZE > /dev/null
say "settings image built ($WORK/nvs.bin)"

# 4. upload firmware then settings

say "uploading the firmware"
"$PIO" run -d "$FIRMWARE" -t upload --upload-port "$PORT" > "$WORK/upload.log" 2>&1 || stop "firmware upload failed, see $WORK/upload.log"
# keep a copy of what was uploaded
cp "$FIRMWARE/.pio/build/controller/firmware.bin" "$FIRMWARE/.pio/build/controller/firmware.elf" "$WORK/"
say "writing the settings into flash at $NVS_START"
"$PY" "$ESPTOOL" --port "$PORT" write-flash $NVS_START "$WORK/nvs.bin" > "$WORK/nvs.log" 2>&1 || stop "settings write failed, see $WORK/nvs.log"

# 5. mark it flashed in the csv

TODAY=$(date +%m-%d)
awk -F, -v OFS=, -v n="$NUMBER" -v d="yes ($TODAY)" 'NR > 1 && $1 == n { $6 = d } { print }' \
    "$HERE/controller_info.csv" > "$HERE/controller_info.csv.new"
mv "$HERE/controller_info.csv.new" "$HERE/controller_info.csv"
say "done: controller $NUMBER is set up"
