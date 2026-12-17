(define-module (gnu system images raspberrypi)
  #:use-module (gnu bootloader)
  #:use-module (gnu image)
  #:use-module ((gnu packages admin) #:select (shepherd-0.10 shepherd-1.0 sudo))
  #:use-module ((gnu packages guile) #:select (guile-3.0 guile-3.0-latest guile-readline))
  #:use-module ((gnu packages ssh) #:select (guile-ssh))
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services networking)
  #:use-module (gnu services shepherd)
  #:use-module (gnu system)
  #:use-module (gnu system file-systems)
  #:use-module (gnu system image)
  #:use-module ((guix config) #:select (%system))
  #:use-module (guix gexp)
  #:use-module (guix platforms arm)
  #:use-module (guix utils)
  #:use-module (nongnu packages linux)
  #:use-module (spartan bootloader raspberrypi)
  #:use-module (spartan packages build-fixes)
  #:use-module (spartan packages firmware)
  #:use-module (spartan packages raspberrypi)
  #:use-module (spartan system build-policy)
  #:use-module (spartan system image)
  #:use-module (spartan services file-systems)
  #:export (make-raspberry-pi-armhf-build-policy
            make-raspberry-pi-aarch64-build-policy
            %rpi2-build-policy %rpi3-build-policy %rpi4-build-policy %rpi5-build-policy
            %rpi-root-file-system
            %rpi-boot-file-system
            %rpi-resize-file-system-service
            rpi-image-type
            rpi2-image-type
            rpi2-barebones-os
            rpi2-barebones-raw-image
            rpi3-barebones-os
            rpi3-barebones-raw-image
            rpi4-image-type
            rpi4-barebones-os
            rpi4-barebones-raw-image
            rpi5-image-type
            rpi5-barebones-os
            rpi5-barebones-raw-image))

;; Guix discovers exported image types in this namespace when the channel is
;; installed. Pi 2 (ARMv7), Pi 3, Pi 4 and Pi 5 (AArch64) share the SD layout,
;; mounts and resize service.

(define %rpi-root-label "Guix")
(define %rpi-boot-label "PIBOOT")

(define %rpi-mixed-packages
  (list guile-3.0 guile-3.0-latest shepherd-0.10 shepherd-1.0
        guile-ssh guile-readline sudo linux-firmware-uncompressed))

(define* (make-raspberry-pi-build-policy system platform-transform kernel
                                       #:key (build-system %system)
                                       (mixed-packages '())
                                       (force-package-transform (lambda (p system) p))
                                       (package-transform (lambda (p system) p)))
  (make-build-policy
   #:system system #:build-system build-system
   #:mixed-packages (append %rpi-mixed-packages (list kernel) mixed-packages)
   #:forced-package-transform force-package-transform
   #:package-transform
   (lambda (p destination)
     (package-transform (platform-transform p destination) destination))))

(define* (make-raspberry-pi-armhf-build-policy
          #:key (build-system %system) (mixed-packages '())
          (force-package-transform (lambda (p system) p))
          (package-transform (lambda (p system) p)))
  "Make an ARMhf Pi policy with the ARMv7 kernel and platform corrections."
  (make-raspberry-pi-build-policy
   "armhf-linux" armhf-package-transform linux-rpi2
   #:build-system build-system #:mixed-packages mixed-packages
   #:force-package-transform force-package-transform
   #:package-transform package-transform))

(define* (make-raspberry-pi-aarch64-build-policy
          #:key (build-system %system) (mixed-packages '())
          (force-package-transform (lambda (p system) p))
          (package-transform (lambda (p system) p)))
  "Make an AArch64 Pi policy with the ARM64 kernel and platform corrections."
  (make-raspberry-pi-build-policy
   "aarch64-linux" aarch64-package-transform linux-arm64-generic
   #:build-system build-system #:mixed-packages mixed-packages
   #:force-package-transform force-package-transform
   #:package-transform package-transform))

;; The Pi OS policies keep GLib (including glib-minimal), Avahi and Guix native.
;; GLib/Avahi cannot use mixed compilation with the pinned cross-introspection
;; graph: it needs unsupported Python-package cross builds.  Guix reaches that
;; same graph through slirp4netns.  Do not add these to the mixed package set.
;;
;; Required Guile corrections run before substitute selection, preserving each
;; recipe's bootstrap graph.  Other recipe corrections remain source fallbacks.

(define %rpi2-build-policy
  (make-raspberry-pi-armhf-build-policy
   #:force-package-transform armhf-guile-time-transform))
(define %rpi3-build-policy
  (make-raspberry-pi-aarch64-build-policy
   #:force-package-transform aarch64-cortex-a53-guile-transform))
(define %rpi4-build-policy (make-raspberry-pi-aarch64-build-policy))
(define %rpi5-build-policy (make-raspberry-pi-aarch64-build-policy))

(define %rpi-root-file-system
  (file-system
   (device (file-system-label %rpi-root-label))
   (mount-point "/")
   (type "ext4")))

(define %rpi-boot-file-system
  (file-system
   (device (file-system-label %rpi-boot-label))
   (mount-point "/boot/firmware")
   (type "vfat")))

(define %rpi-resize-file-system-service
  ;; Hosts include this service for both initial boot and later guix deploys.
  (service resize-file-system-service-type
           (resize-file-system-configuration
             (file-system %rpi-root-file-system))))

(define (rpi-services)
  (cons* (service dhcpcd-service-type)
         (service ntp-service-type)
         %rpi-resize-file-system-service
         (modify-services %base-services
           (guix-service-type config =>
             (let ((guix (guix-configuration-guix config)))
               (guix-configuration
                (inherit config)
                (guix guix)
                ;; Keep trust files on the same routed Guix package, rather
                ;; than pulling a second, unadapted Guix into the image.
                (authorized-keys
                 (list (file-append guix "/share/guix/berlin.guix.gnu.org.pub")
                       (file-append guix "/share/guix/bordeaux.guix.gnu.org.pub")))))))))

;; Pi 2 Model B v1.0/v1.1: BCM2836, Cortex-A7, 32-bit ARMv7 hard float.
(define rpi2-barebones-os-base
  (operating-system
   (host-name "raspberrypi2")
   (timezone "Etc/UTC")
   (locale "en_US.utf8")
   (kernel linux-rpi2)
   (kernel-arguments
    (append '("console=ttyAMA0,115200" "console=tty1")
            %default-kernel-arguments))
   ;; Include runtime blobs for attached devices as well as boot firmware.
   (firmware (cons linux-firmware-uncompressed
                   %base-firmware))
   ;; multi_v7_defconfig builds the Pi's SD host and ext4 drivers in.
   (initrd-modules '())
   (packages %base-packages)
   (bootloader
    (bootloader-configuration
     (bootloader u-boot-rpi-2-bootloader)
     (targets (list (file-system-mount-point %rpi-boot-file-system)))))
   (file-systems
    (append (list %rpi-root-file-system %rpi-boot-file-system)
            %base-file-systems))
   (services (rpi-services))))

(define rpi2-barebones-os
  (with-build-policy rpi2-barebones-os-base %rpi2-build-policy))

(define rpi3-barebones-os-base
  (operating-system
   (host-name "raspberrypi3")
   (timezone "Etc/UTC")
   (locale "en_US.utf8")
   ;; Pi 3 and Pi 4 Model B share this kernel. On upgrades, check the resolved
   ;; .config (or /proc/config.gz), since defconfig omits Kconfig defaults.
   ;;
   ;; SD root has no storage modules in the initrd: CONFIG_ARCH_BCM2835=y,
   ;; CONFIG_MMC=y, CONFIG_MMC_BLOCK=y and CONFIG_EXT4_FS=y. The Pi 3 needs
   ;; CONFIG_MMC_BCM2835=y; the Pi 4's BCM2711 eMMC2 controller needs
   ;; CONFIG_MMC_SDHCI_IPROC=y (defaults to y with CONFIG_ARCH_BCM_IPROC=y
   ;; in Linux 7.2). Also check CONFIG_VFAT_FS for /boot/firmware.
   ;;
   ;; Ethernet (y or m): Pi 3 uses CONFIG_USB_DWC2 in host-capable mode,
   ;; CONFIG_USB_USBNET and CONFIG_USB_NET_SMSC95XX. Pi 4 uses CONFIG_BCMGENET
   ;; and CONFIG_BROADCOM_PHY.
   ;; Wi-Fi: CONFIG_BRCMFMAC=m (or y), CONFIG_BRCMFMAC_SDIO=y,
   ;; CONFIG_PWRSEQ_SIMPLE and CONFIG_FW_LOADER.
   ;; Bluetooth: CONFIG_BT and CONFIG_BT_HCIUART (y or m),
   ;; CONFIG_BT_HCIUART_SERDEV=y and CONFIG_BT_HCIUART_BCM=y.
   ;; Keep the board-specific DTBs and radio firmware available too.
   (kernel linux-arm64-generic)
   ;; Firmware-side WPA handshakes time out on the Pi 3. Let wpa_supplicant
   ;; handle them instead; bit 13 disables brcmfmac's FWSUP feature.
   (kernel-arguments (cons "brcmfmac.feature_disable=0x2000"
                           %default-kernel-arguments))
   ;; On a native-output miss, install the blobs with runner-native tools.
   (firmware (cons* linux-firmware-uncompressed
                    rpi3-bluetooth-firmware
                    %base-firmware))
   (initrd-modules '())
   (packages %base-packages)
   (bootloader
    (bootloader-configuration
     (bootloader u-boot-rpi-arm64-bootloader)
     (targets (list (file-system-mount-point %rpi-boot-file-system)))))
   (file-systems
    (append (list %rpi-root-file-system %rpi-boot-file-system)
            %base-file-systems))
   (services (rpi-services))))

(define rpi3-barebones-os
  (with-build-policy rpi3-barebones-os-base %rpi3-build-policy))

(define rpi4-barebones-os-base
  (operating-system
   (inherit rpi3-barebones-os-base)
   (host-name "raspberrypi4")
   (kernel-arguments %default-kernel-arguments)
   (firmware (cons* linux-firmware-uncompressed
                    rpi4-bluetooth-firmware
                    %base-firmware))
   (packages %base-packages)
   (services (rpi-services))))

(define rpi4-barebones-os
  (with-build-policy rpi4-barebones-os-base %rpi4-build-policy))

(define rpi5-barebones-os-base
  ;; BCM2712 needs both bcm2712[-d]-rpi-5-b DTBs. On kernel upgrades check
  ;; CONFIG_MMC_SDHCI_BRCMSTB=y and CONFIG_PINCTRL_BCM2712=y for microSD root,
  ;; plus CONFIG_EXT4_FS=y. RP1 Ethernet/USB need CONFIG_PCIE_BRCMSTB,
  ;; CONFIG_MISC_RP1, CONFIG_MACB and CONFIG_USB_DWC3 (built in or modules).
  (operating-system
   (inherit rpi4-barebones-os-base)
   (host-name "raspberrypi5")
   (firmware (cons linux-firmware-uncompressed %base-firmware))
   (bootloader
    (bootloader-configuration
     (bootloader u-boot-rpi-5-bootloader)
     (targets (list (file-system-mount-point %rpi-boot-file-system)))))))

(define rpi5-barebones-os
  (with-build-policy rpi5-barebones-os-base %rpi5-build-policy))

(define initialize-rpi-boot-partition
  ;; Firmware and U-Boot live on FAT. Guix installs extlinux.conf on root.
  #~(lambda* (root #:key bootloader-package #:allow-other-keys)
      (#$install-rpi-boot-files bootloader-package root)))

(define rpi-image-type
  (image-type
   (name 'rpi-raw)
   (constructor
    (lambda (os)
      (image
       (name 'rpi-raw)
       (format 'disk-image)
       (platform aarch64-linux)
       (operating-system os)
       (partition-table-type 'mbr)
       (volatile-root? #f)
       (partitions
        (list
         (partition
          (size (* 256 (expt 2 20)))
          (offset root-offset)
          (label %rpi-boot-label)
          (file-system "fat32")
          ;; No 'esp flag: the Pi ROM needs an ordinary FAT partition type,
          ;; not MBR type 0xEF. /boot/firmware also survives Guix image's OS
          ;; rewriting without an ESP flag (unlike the special /boot/efi).
          (initializer initialize-rpi-boot-partition))
         (partition
          (inherit root-partition)
          (label %rpi-root-label)))))))))

(define rpi2-image-type
  (image-type
   (name 'rpi2-raw)
   (constructor
    (lambda (os)
      (image
       (inherit (os->image os #:type rpi-image-type))
       (name 'rpi2-raw)
       (platform armv7-linux))))))

(define rpi4-image-type
  (image-type
   (name 'rpi4-raw)
   (constructor
    (lambda (os)
      (image
       (inherit (os->image os #:type rpi-image-type))
        (name 'rpi4-raw))))))

(define rpi5-image-type
  (image-type
   (name 'rpi5-raw)
   (constructor
    (lambda (os)
      (image
       (inherit (os->image os #:type rpi-image-type))
       (name 'rpi5-raw))))))

(define rpi2-barebones-raw-image
  (image
   (inherit (os->image rpi2-barebones-os #:type rpi2-image-type))
   (name 'rpi2-barebones-raw-image)))

(define rpi3-barebones-raw-image
  (image
   (inherit (os->image rpi3-barebones-os #:type rpi-image-type))
   (name 'rpi3-barebones-raw-image)))

(define rpi4-barebones-raw-image
  (image
   (inherit (os->image rpi4-barebones-os #:type rpi4-image-type))
    (name 'rpi4-barebones-raw-image)))

(define rpi5-barebones-raw-image
  (image
   (inherit (os->image rpi5-barebones-os #:type rpi5-image-type))
   (name 'rpi5-barebones-raw-image)))

rpi3-barebones-raw-image
