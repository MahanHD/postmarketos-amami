# Building and flashing

All of this targets postmarketOS v26.06 rather than edge. On edge the
`device-sony-amami` package has been archived and there's no binary for it, while
v26.06 still has it in `device/testing/` with prebuilt armv7 packages.

## pmbootstrap

    pmbootstrap init      # device sony-amami, channel v26.06, UI xfce4

`channels.cfg` sets `recommended=edge`, so you have to pick v26.06 deliberately.

## Applying the patches

The exact recipe is in `recipe/`: the kernel APKBUILD and config as this port builds
them. Copy both, plus every patch the APKBUILD's `source=` list names, into the kernel
aport, then refresh the checksums and build:

    P=$(pmbootstrap config aports)/device/testing/linux-postmarketos-qcom-msm8974
    cp recipe/APKBUILD recipe/config-postmarketos-qcom-msm8974.armv7 "$P/"
    cp patches/*.patch "$P/"
    pmbootstrap checksum linux-postmarketos-qcom-msm8974
    pmbootstrap build linux-postmarketos-qcom-msm8974 --arch armv7

`patches/` holds exactly the patches the APKBUILD names; `patches/parked/` and
`patches/debug/` are not built (their READMEs explain each). The Adreno 330 firmware (`a330_pm4.fw`,
`a330_pfp.fw`) comes from linux-firmware and has to sit next to the APKBUILD too,
because it is built into the image.

## Installing

    pmbootstrap install

Then the rootfs goes on by booting TWRP and dd'ing the image to
`/dev/block/mmcblk0p25`, and the boot image to `/dev/block/mmcblk0p14` either
over fastboot or with dd from a running system.

## Flashing notes

The bootloader's fastboot is minimal. It won't take a ~2 GiB image (`data too
large`) and it rejects sparse images (`Unknown chunk type`), so the rootfs has to
go on by booting TWRP and dd'ing the combined image to `/dev/block/mmcblk0p25`.
Boot partition is `mmcblk0p14`, 20 MiB.

Once postmarketOS is up, much the fastest way to iterate is writing boot images
straight to the boot partition over SSH:

    cat boot.img | ssh user@172.16.42.1 'sudo dd of=/dev/mmcblk0p14 bs=1M'

That is only half an update, though. Not everything is built in: `QCOM_SPMI_VADC`
and `QCOM_VADC_COMMON` are modules, and modules live on the rootfs, so writing the
boot partition alone leaves the old ones in place. Worse, vermagic only encodes
the version and SMP/PREEMPT, not the build number, so stale modules load without a
word of complaint. A patch touching both a built-in and a module then looks half
applied, which is a genuinely confusing thing to debug. Install the package as
well:

    scp linux-...apk user@172.16.42.1:/tmp/
    ssh user@172.16.42.1 'sudo apk add --allow-untrusted /tmp/linux-...apk'

`systemctl reboot bootloader` doesn't work on this device, in case you try it.

## Iterating on the kernel

Once the device is up, the fastest loop needs no fastboot at all, but it does
need two steps rather than one. `QCOM_SPMI_VADC` and `QCOM_VADC_COMMON` are
modules, and modules come from the rootfs, so writing the boot partition only
updates the built-in drivers. Stale modules load silently, because vermagic
doesn't encode the build number, and a patch touching both a built-in and a
module then appears to be half applied:

    scp linux-...-rNN.apk user@172.16.42.1:/tmp/
    ssh user@172.16.42.1 'sudo apk add --allow-untrusted /tmp/linux-...-rNN.apk'
    ssh user@172.16.42.1 'sudo dd of=/dev/disk/by-partlabel/boot bs=1M conv=fsync' < boot-rNN.img
    ssh user@172.16.42.1 'sudo reboot'

Installing the package also regenerates `/boot/initramfs`, which is worth picking
up, but `boot-deploy` writes its own `/boot/boot.img` with a `quiet splash
plymouth...` command line. Build the image yourself with `tools/mkbootimg.py`, which holds the
command line this port needs (`msm.vram=256m cma=320M` and the rest).

## Afterwards

WiFi needs one setting, explained in `notes.md`:

    # /etc/NetworkManager/conf.d/98-wifi-powersave.conf
    [connection]
    wifi.powersave = 2

Without it the radio associates and then immediately drops the link. Scanning needs
no setting: `0010` makes the driver use the software scan on this firmware, which
advertises an offloaded scan it does not implement (the old `scan_offload` option
is gone). `CONFIG_WCN36XX_DEBUGFS=y`, already in the config, exposes the firmware's
capability list that shows why.

The camera needs the patched libcamera from `recipe/libcamera` (copy it over
`pmaports/temp/libcamera`, then `pmbootstrap checksum libcamera` and build), plus:

    sudo install -m 644 userspace/50-dma-heap.rules /etc/udev/rules.d/
    sudo install -D -m 644 userspace/libcamera-configuration.yaml /etc/libcamera/configuration.yaml
    sudo apk add snapshot xdg-user-dirs
    xdg-user-dirs-update

GTK4 apps, Snapshot and Megapixels among them, also need the Mesa from `recipe/mesa`:
with Alpine's, GTK's GL renderer hangs the Adreno 330 within seconds. Copy it over
`pmaports/temp/mesa`, build it, and install the six packages listed in
`recipe/README.md`.

For Megapixels, build `recipe/libmegapixels` and `recipe/megapixels` the same way (as
`pmaports/temp/libmegapixels` and `pmaports/temp/megapixels`), install both, and add
this phone's config and colour profile:

    sudo install -m 644 userspace/megapixels/* /usr/share/megapixels/config/

Snapshot saves to the XDG pictures folder and refuses to take a photo without one, hence
`xdg-user-dirs`. Reboot after upgrading libcamera, so WirePlumber loads the new one.

Audio has no sound yet (see `next-steps.md`), so the codec driver stays off at boot;
loaded, it only adds a sound card that stays silent:

    sudo install -m 644 userspace/amami-audio-off.conf /etc/modprobe.d/

On a development phone it saves time to have the desktop come back on its own. The
image sets up autologin, but LightDM applies it only when it starts, so a session that
ends (a logout, or a crash of the session) leaves the greeter up. `userspace/lightdm`
restarts LightDM when a session ends:

    sudo install -m 755 userspace/lightdm/relogin.sh /etc/lightdm/
    sudo install -m 644 userspace/lightdm/60-relogin.conf /etc/lightdm/lightdm.conf.d/
    sudo systemctl restart lightdm

Bluetooth needs the service from `userspace/`, which gives the controller the
factory address out of the TA partition. Without it bluetoothd reports no
default controller at all:

    sudo install -m 755 userspace/amami-factory-macs /usr/local/bin/
    sudo install -m 644 userspace/amami-bluetooth-mac.service /etc/systemd/system/
    sudo systemctl enable --now amami-bluetooth-mac.service

It needs nothing but python3 and `rfkill`, both already present. Check it with
`bluetoothctl show`, which should report the controller powered on with a
`BC:6E:64:...` address. `notes.md` explains where that address comes from.

The same script will give WiFi its factory address, on one named connection so
that other networks keep postmarketOS's randomised default:

    sudo amami-factory-macs wlan "<connection name>"

That one is a one-shot, not a service; it edits the connection and stays put.
Expect a new DHCP lease afterwards, because it is a different MAC.

Masking `NetworkManager-wait-online.service` used to be necessary here. It isn't
any more, now that WiFi actually connects.

The journal is capped at 64 MB; on a phone it had grown to 617 MB:

    sudo install -D -m 644 userspace/98-journal-size.conf /etc/systemd/journald.conf.d/98-journal-size.conf
    sudo systemctl restart systemd-journald

The UPower workaround that used to live here is no longer needed. With `0005` the
battery reports a real percentage, so `/etc/UPower/UPower.conf` can stay at its
defaults, `AllowRiskyCriticalPowerAction=false` and `CriticalPowerAction=PowerOff`.
PowerOff rather than the upstream HybridSleep default, because this device has no
working hibernate to fall back on.

## Sensors

The gyroscope, magnetometer and proximity sensor hang off the DSP rather than
any I2C bus the application processor can see, so they need two files and no
patches at all.

First the DSP firmware, out of the LineageOS 18.1 zip. Its system image is a
brotli-compressed sparse transfer list, which `sdat2img.py` (github.com/xpirt/sdat2img)
turns into ext4, and
`debugfs` reads that without mounting or root. Work on a real disk, not `/tmp`: the
image is 2.3 GiB.

    unzip -o lineage-18.1-*.zip system.new.dat.br system.transfer.list -d work/
    cd work
    brotli -d -f system.new.dat.br -o system.new.dat
    python3 sdat2img.py system.transfer.list system.new.dat system.img
    debugfs -R "ls -l /etc/firmware" system.img
    debugfs -R "dump /etc/firmware/adsp.mdt adsp.mdt" system.img    # and adsp.b00-b11

Then install it:

    sudo install -m 644 adsp.mdt adsp.b0? adsp.b1? /lib/firmware/

That alone gets `remoteproc2` booting at every boot. Then the sensor registry:

    sudo mkdir -p /lib/firmware/qcom/sensors
    sudo install -m 644 sns.reg /lib/firmware/qcom/sensors/sns.reg

Check it with `ls /sys/bus/iio/devices/`, which should gain `qcom-smgr-accel`,
`qcom-smgr-gyro`, `qcom-smgr-mag` and `qcom-smgr-prox` about thirty seconds into
the boot. The accelerometer needs `0007`; without it the other three still come
up and it alone is missing.

These drivers are modules, so testing a change to them is a `.ko` swap and a
restart of the DSP rather than a kernel flash:

    sudo cp qcom_sns_reg.ko.zst /lib/modules/6.16.12/kernel/drivers/soc/qcom/
    sudo depmod -a
    echo stop > /sys/class/remoteproc/<adsp>/state
    sudo rmmod qcom_sns_reg && sudo modprobe qcom_sns_reg
    echo start > /sys/class/remoteproc/<adsp>/state

Find `<adsp>` by reading `/sys/class/remoteproc/*/name`, because the numbering
moves between boots.

### Getting sns.reg

There is no copy in any ROM: Android's sensor daemon generates it on first boot.
It is also not in TA, and pmaports ships registries only for sdm845-era devices.
So it has to come off an Android install on the phone itself, and since
postmarketOS lives inside the `userdata` partition, installing Android destroys
it. Back up first:

    ssh phone 'sudo dd if=/dev/mmcblk0p25 bs=4M | gzip -1' > userdata.img.gz
    ssh phone 'sudo dd if=/dev/mmcblk0p14 bs=1M | gzip -6' > boot.img.gz

Then flash TWRP to `FOTAKernel`, LineageOS `system.img` to `system` (2.27 GiB,
unused by postmarketOS) and its `boot.img` to `boot`, all with `dd` from the
running system. `fastboot boot twrp.img` - Volume Up while plugging in the cable
gives the blue LED - then format data, which TWRP will not do to an empty
partition:

    mke2fs -t ext4 -m 0 -L data /dev/block/mmcblk0p25

Boot Android and let it reach the setup wizard; the sensor daemon runs long
before that, so there is no need to complete it. LineageOS builds are
`userdebug` and adb came up already authorised, so no developer options are
needed:

    adb root && adb pull /data/misc/sensors/sns.reg

`dumpsys sensorservice` is worth saving too, since it names the parts.

### Restoring afterwards

Send the image compressed and decompress on the phone. Pushing 12 GB of
uncompressed data through `adb exec-in` corrupted the GPT partition entry array
here - one byte in a partition name, plus a bogus fourth entry - which is enough
that the initramfs, which counts subpartitions with `fdisk` before calling
`losetup`, refuses to boot. Decompressing on the device puts gzip's CRC across
the whole transfer instead. Busybox `nc` in the initramfs is connect-only, so
listen on the host:

    host:  ncat -l 5555 --send-only < userdata.img.gz
    phone: nc 172.16.42.2 5555 | gzip -d | dd of=/dev/mmcblk0p25 bs=1048576

Then restore `boot` the same way and reboot. Verify with `fdisk -l
/dev/mmcblk0p25`, which must show exactly two partitions, both named `primary`.
If boot still stops in the initramfs it exposes a telnet debug shell on port 23.
