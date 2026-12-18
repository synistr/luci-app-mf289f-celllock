# A USB composite device with three serial functions and a QMI data function.
# Paths deliberately have different suffixes. No real modem nodes are opened.
make_usb() {
    local usb=$1 wd=$2 net=$3 start=$4 base=${1##*/} fn number name
    mkdir -p "$usb" "$sys/class/net" "$sys/bus/usb/drivers/qmi_wwan"
    echo 19d2 > "$usb/idVendor"
    echo 1432 > "$usb/idProduct"
    echo 4 > "$usb/devnum"
    for number in 0 1 2; do
        fn=$usb/$base:1.$number
        name=ttyUSB$((start+number))
        mkdir -p "$fn/$name" "$sys/class/tty/$name"
        echo "0$number" > "$fn/bInterfaceNumber"
        ln -s "$fn/$name" "$sys/class/tty/$name/device"
    done
    fn=$usb/$base:1.3
    mkdir -p "$fn/net/$net/statistics" "$fn/usbmisc/$wd" "$sys/class/usbmisc/$wd"
    echo 03 > "$fn/bInterfaceNumber"
    echo 1024 > "$fn/net/$net/statistics/rx_bytes"
    ln -s "$sys/bus/usb/drivers/qmi_wwan" "$fn/driver"
    ln -s "$fn" "$sys/class/usbmisc/$wd/device"
    ln -s "$fn/net/$net" "$sys/class/net/$net"
}

make_mux() {
    mkdir -p "$sys/class/net/$2/statistics"
    echo 4096 > "$sys/class/net/$2/statistics/rx_bytes"
    ln -s "$sys/class/net/$1" "$sys/class/net/$2/lower_$1"
}
