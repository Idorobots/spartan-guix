(define-module (spartan packages pinephone)
  #:use-module (gnu packages android)
  #:use-module (gnu packages base)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages bootloaders)
  #:use-module (gnu packages firmware)
  #:use-module (gnu packages glib)
  #:use-module ((gnu packages gnome) #:select (libgudev))
  #:use-module (gnu packages linux)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages man)
  #:use-module (gnu packages curl)
  #:use-module (gnu packages libusb)
  #:use-module (guix build-system copy)
  #:use-module (guix build-system meson)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages mobile-broadband)
  #:export (linux-pinephone %pinephone-kernel-options
            crust-pinephone u-boot-pinephone eg25-manager
            pinephone-modem-firmware pinephone-modem-stock-firmware
            pinephone-modem-efs-recovery))

(define %pinephone-kernel-options
  ;; Augment upstream's pinephone_defconfig with Guix initrd support and the
  ;; mac80211 driver.  Do not bind the legacy vendor driver to the same chip.
  '(("CONFIG_ARCH_SUNXI" . #t)
    ("CONFIG_BLK_DEV_INITRD" . #t)
    ("CONFIG_RD_GZIP" . #t)
    ("CONFIG_RD_ZSTD" . #t)
    ("CONFIG_DEVTMPFS" . #t)
    ("CONFIG_MMC" . #t)
    ("CONFIG_MMC_BLOCK" . #t)
    ("CONFIG_MMC_SUNXI" . #t)
    ("CONFIG_EXT4_FS" . #t)
    ;; Guix grants ping CAP_NET_RAW on /run/privileged/bin/ping.  With /run
    ;; on the ext4 root, security.capability xattrs require this option.
    ("CONFIG_EXT4_FS_SECURITY" . #t)
    ("CONFIG_VFAT_FS" . #t)
    ("CONFIG_SERIAL_8250_CONSOLE" . #t)
    ("CONFIG_SERIAL_8250_DW" . #t)
    ("CONFIG_GPIOLIB" . #t)
    ("CONFIG_GPIO_CDEV" . #t)
    ("CONFIG_INPUT_EVDEV" . #t)
    ("CONFIG_KEYBOARD_GPIO" . #t)
    ("CONFIG_KEYBOARD_PINEPHONE" . #t)
    ("CONFIG_IP5XXX_POWER" . #t)
    ("CONFIG_PPKB_POWER_MANAGER" . #t)
    ("CONFIG_MODEM_POWER" . #f)
    ("CONFIG_WLAN" . #t)
    ("CONFIG_WLAN_VENDOR_REALTEK" . #t)
    ("CONFIG_RTL8723CS" . #f)
    ("CONFIG_MAC80211" . m)
    ("CONFIG_RTW88" . m)
    ("CONFIG_RTW88_8723CS" . m)
    ("CONFIG_FW_LOADER" . #t)
    ("CONFIG_FW_LOADER_COMPRESS" . #t)
    ("CONFIG_FW_LOADER_COMPRESS_ZSTD" . #t)
    ("CONFIG_USB" . m)
    ("CONFIG_USB_EHCI_HCD" . m)
    ("CONFIG_USB_EHCI_HCD_PLATFORM" . m)
    ("CONFIG_USB_SERIAL_OPTION" . m)
    ("CONFIG_USB_WDM" . m)
    ("CONFIG_USB_NET_QMI_WWAN" . m)
    ("CONFIG_USB_NET_CDC_MBIM" . m)
    ("CONFIG_TYPEC_ANX7688" . #t)
    ("CONFIG_DRM_LIMA" . m)
    ("CONFIG_DRM_SUN4I" . #t)
    ("CONFIG_FRAMEBUFFER_CONSOLE" . #t)))

(define pinephone-modem-power-patch
  ;; eg25-manager owns the GPIOs.  The kernel's alternative modem-power
  ;; driver must not claim them; preserve the ring-indicator wakeup input.
  ;; Clayton Craft / postmarketOS, GPL-2.0, also used by Mobile NixOS.
  (origin
    (method url-fetch)
    (uri (string-append
          "https://gitlab.com/postmarketOS/pmaports/-/raw/"
          "164e9f010dcf56642d8e6f422a994b927ae23f38/"
          "device/main/linux-postmarketos-allwinner/"
          "0007-dts-pinephone-drop-modem-power-node.patch"))
    (file-name "pinephone-eg25-manager.patch")
    (sha256 (base32 "0r15yiasmk51fsvvfni8zzacdkn069gm4d9wxvs42cv6cfffmnav"))))

(define (spartan-kernel-patch name)
  (local-file
   (canonicalize-path
    (search-path %load-path (string-append "spartan/patches/" name)))))

(define linux-pinephone
  (let* ((version "6.17.5")
         (source
          (origin
            (method url-fetch)
            (uri (string-append "https://codeberg.org/megi/linux/archive/"
                                "orange-pi-6.17-20251026-1441.tar.gz"))
            (file-name (string-append "linux-pinephone-" version ".tar.gz"))
            (sha256 (base32 "192gy9kks5pg6cnrxfld1nvv5p7hdpnwzcg3q0baja5lajx73snl"))
            (patches (list pinephone-modem-power-patch
                           (spartan-kernel-patch
                            "linux-rtw88-8703b-card-enable.patch")
                           (spartan-kernel-patch
                            "linux-rtw88-8703b-lps-pci-only.patch")
                           (spartan-kernel-patch
                            "linux-rtw88-tx-report-timeout.patch")))))
         (base
          ((@@ (gnu packages linux) make-linux*)
           version source '("aarch64-linux") '()
           #:extra-version "pinephone"
           #:defconfig "pinephone_defconfig"
           #:extra-options
           (append %pinephone-kernel-options
                   ((@@ (gnu packages linux) default-extra-linux-options) version)))))
    (package
      (inherit base)
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:phases phases)
          #~(modify-phases #$phases
              (add-after 'configure 'check-pinephone-options
                (lambda _
                  (use-modules (ice-9 textual-ports))
                  (let ((config (call-with-input-file ".config" get-string-all)))
                    (for-each
                     (lambda (option)
                       (let ((line
                              (string-append (car option)
                                             (case (cdr option)
                                               ((#t) "=y\n")
                                               ((m) "=m\n")
                                               (else " is not set\n")))))
                         (unless (string-contains config line)
                           (error "Required PinePhone kernel option changed" line))))
                     '#$%pinephone-kernel-options))))))))
      (home-page "https://codeberg.org/megi/linux")
      (synopsis "Linux for the original Allwinner A64 PinePhone")
      (description
       "Ondrej Jirman's Allwinner Linux tree with PinePhone display, power,
Wi-Fi, keyboard and charging support.  The device tree delegates EG25 modem
power management to eg25-manager.  This targets the original PinePhone, with
the 1.2 device tree used by postmarketOS Community Edition hardware.")
      (license license:gpl2))))

(define crust-pinephone
  ;; The public Crust packages use this same platform factory.  Only the SCP
  ;; firmware is needed: U-Boot embeds it, so no runtime loader is necessary.
  ((@@ (gnu packages firmware) make-crust-firmware) "pinephone"))

(define u-boot-pinephone
  (make-u-boot-sunxi64-package
   "pinephone" "aarch64-linux-gnu" (delay crust-pinephone)
   ;; Match postmarketOS's conservative default rather than overclock DRAM.
   #:configs '("CONFIG_DRAM_CLK=528")))

(define eg25-manager
  (package
    (name "eg25-manager")
    (version "0.5.2")
    (source
     (origin
       (method url-fetch)
       (uri (string-append "https://gitlab.com/mobian1/eg25-manager/-/archive/"
                           version "/eg25-manager-" version ".tar.gz"))
       (sha256 (base32 "0aypb62bn76j9wqzgvry1db1qg0lb0vfq6fd2p7wz5sc2g4ksnkc"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:tests? #f                       ;upstream has no test suite
      #:configure-flags #~'("--libdir=lib")
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'patch-paths
            (lambda _
              (substitute* "udev/80-modem-eg25.rules"
                (("/bin/grep") #$(file-append grep "/bin/grep")))))
          (add-after 'install 'remove-systemd-units
            (lambda _
              (delete-file-recursively (string-append #$output "/lib/systemd")))))))
    (native-inputs (list `(,glib "bin") pkg-config scdoc))
    (inputs (list curl glib libgpiod libgudev libusb modem-manager-next))
    (home-page "https://gitlab.com/mobian1/eg25-manager")
    (synopsis "Power and suspend management for the PinePhone EG25-G modem")
    (description
     "EG25 Manager performs GPIO power sequencing, AT configuration and
sleep/wakeup coordination for the Quectel EG25-G.  It integrates with
ModemManager and the logind D-Bus interface, including elogind on Guix.")
    (license license:gpl3+)))

(define pinephone-modem-firmware
  (package
    (name "pinephone-modem-firmware")
    (version "0.8.0")
    (source
     (origin
       (method url-fetch)
       (uri (string-append
             "https://github.com/the-modem-distro/pinephone_modem_sdk/releases/download/"
             version "/package.tar.gz"))
       (file-name (string-append name "-" version ".tar.gz"))
       (sha256 (base32 "1pa10mbdgfc1zapldlnrpx5xcy0jbny53m7fj2a524a9mx07hd1x"))))
    (build-system copy-build-system)
    (arguments
     (list
      #:strip-binaries? #f
      #:validate-runpath? #f
      #:install-plan
      #~'(("appsboot.mbn" "share/pinephone-modem-firmware/")
          ("boot-mdm9607.img" "share/pinephone-modem-firmware/")
          ("rootfs-mdm9607.ubi" "share/pinephone-modem-firmware/")
          ("recoveryfs.ubi" "share/pinephone-modem-firmware/")
          ("shasums.txt" "share/pinephone-modem-firmware/"))
      #:phases
      #~(modify-phases %standard-phases
          (replace 'unpack
            (lambda* (#:key source #:allow-other-keys)
              ;; The release is flat, not wrapped in a top-level directory.
              (invoke "tar" "xf" source)))
          (add-after 'unpack 'verify-release
            (lambda _ (invoke "sha512sum" "-c" "shasums.txt")))
          (add-after 'install 'install-flasher
            (lambda _
              (let ((bin (string-append #$output "/bin"))
                    (payload (string-append #$output "/share/pinephone-modem-firmware")))
                ;; Only installed payloads belong in the installed manifest;
                ;; upstream's flashall is checked before shebang rewriting.
                (substitute* (string-append payload "/shasums.txt")
                  (("[^\n]*flashall[^\n]*\n") ""))
                (mkdir-p bin)
                (call-with-output-file (string-append bin "/pinephone-modem-flash")
                  (lambda (port)
                    (display
                     (string-append
                      "#!" #$(file-append bash-minimal "/bin/sh") "\nset -eu\n"
                      "if [ \"${1:-}\" = --help ] || [ $# -ne 1 ]; then\n"
                      "  printf 'Usage: pinephone-modem-flash /dev/ttyUSB2\\nRun on the PinePhone as root; see docs/pinephone.org.\\n'\n"
                      "  [ \"${1:-}\" = --help ]; exit\nfi\n"
                      "[ \"$(" #$(file-append coreutils "/bin/id") " -u)\" = 0 ]\n"
                      "[ -c \"$1\" ]\n"
                      "printf 'AT+QFASTBOOT\\r' > \"$1\"\n"
                      "fastboot=" #$(file-append fastboot "/bin/fastboot") "\n"
                      ;; Stock firmware need not implement this command; the
                      ;; community bootloader uses it to cancel its timeout.
                      "\"$fastboot\" oem stay || :\n"
                      "cd " payload "\n"
                      "\"$fastboot\" flash aboot appsboot.mbn\n"
                      "\"$fastboot\" reboot\n"
                      #$(file-append coreutils "/bin/sleep") " 1\n"
                      "\"$fastboot\" oem stay\n"
                      "\"$fastboot\" flash:raw boot boot-mdm9607.img\n"
                      "\"$fastboot\" flash:raw recovery boot-mdm9607.img\n"
                      "\"$fastboot\" flash system rootfs-mdm9607.ubi\n"
                      "\"$fastboot\" flash recoveryfs recoveryfs.ubi\n"
                      "\"$fastboot\" reboot\n") port)))
                (chmod (string-append bin "/pinephone-modem-flash") #o755)))))))
    (home-page "https://github.com/the-modem-distro/pinephone_modem_sdk")
    (synopsis "Optional community firmware images for the EG25-G modem")
    (description
     "The Modem Distro replaces the EG25-G bootloader, kernel and userspace
with community-maintained firmware.  This package installs the published binary
release and an explicitly invoked flashing command.  Installing it never
flashes the modem.  Existing Qualcomm TrustZone and ADSP firmware remains on
the modem; it is not replaced by this package.")
    (license (list license:gpl2 license:gpl3 license:bsd-3))))

;; Quectel stock recovery images mirrored by Biktorgj, from branch
;; EG25GGBR07A08M2G_30.006.30.006.  Pin its commit rather than a moving branch.
;; NON-HLOS.ubi is the ADSP/baseband image used with the community firmware;
;; the complete update/ tree and contents.xml also support stock/EDL recovery.
(define pinephone-modem-stock-firmware
  (let ((commit "8b89b7d9ecf4af74674eb56c62aad8ca3f69aece"))
    (package
      (name "pinephone-modem-stock-firmware")
      (version "30.006.30.006")
      (source
       (origin
         (method url-fetch)
         (uri (string-append
               "https://codeload.github.com/Biktorgj/quectel_eg25_recovery/tar.gz/"
               commit))
         (file-name (string-append "quectel-eg25-recovery-" version ".tar.gz"))
         (sha256 (base32 "1phx30sgc4lq21l20sl20lbrr3lr738iy191gv10rqc6g3ivrnxd"))))
      (build-system copy-build-system)
      (arguments
       (list
        #:strip-binaries? #f
        #:validate-runpath? #f
        #:patch-shebangs? #f
        #:install-plan
        #~'(("update" "share/pinephone-modem-stock-firmware/update")
            ("contents.xml" "share/pinephone-modem-stock-firmware/")
            ("md5.txt" "share/pinephone-modem-stock-firmware/")
            ("firmware.md5" "share/pinephone-modem-stock-firmware/")
            ("README.md" "share/doc/pinephone-modem-stock-firmware/")
            ("board.jpg" "share/doc/pinephone-modem-stock-firmware/"))
        #:phases
        #~(modify-phases %standard-phases
            (add-after 'unpack 'verify-firmware
              (lambda _
                (use-modules (ice-9 rdelim) (srfi srfi-13))
                ;; Convert the vendor's DOS-path manifest to md5sum format.
                ;; It also lists upgrade/targetfiles.zip, absent upstream and
                ;; not part of this package.  Keep the original md5.txt intact.
                (call-with-output-file "firmware.md5"
                  (lambda (output)
                    (call-with-input-file "md5.txt"
                      (lambda (input)
                        (let loop ((line (read-line input)))
                          (unless (eof-object? line)
                            (let ((fields (string-split (string-trim-right line) #\:)))
                              (when (and (= 3 (length fields))
                                         (string=? "FILE" (car fields))
                                         (or (string=? "\\contents.xml" (cadr fields))
                                             (string-prefix? "\\update\\" (cadr fields))))
                                (format output "~a  ~a~%" (caddr fields)
                                        (string-map
                                         (lambda (c) (if (char=? c #\\) #\/ c))
                                         (substring (cadr fields) 1)))))
                            (loop (read-line input))))))))
                (invoke "md5sum" "--check" "firmware.md5")))
            (add-after 'install 'install-release-notes
              (lambda _
                (for-each
                 (lambda (file)
                   (install-file file
                                 (string-append #$output
                                                "/share/doc/pinephone-modem-stock-firmware")))
                 (find-files "." "\\.pdf$"))))
            (add-after 'install-release-notes 'verify-installed-firmware
              (lambda _
                (with-directory-excursion
                    (string-append #$output "/share/pinephone-modem-stock-firmware")
                  (invoke "md5sum" "--check" "firmware.md5")))))))
      (home-page "https://github.com/Biktorgj/quectel_eg25_recovery")
      (synopsis "Quectel EG25-G stock modem firmware and recovery images")
      (description
       "This package installs the stock EG25GGBR07A08M2G_30.006.30.006 firmware
mirrored by Biktorgj.  It includes the NON-HLOS.ubi ADSP/baseband image, stock
bootloader, kernels, filesystems, and EDL programmer and partition data, with
upstream recovery documentation and release notes.  The firmware is fetched
from a fixed GitHub commit and installed without modifying the images.
Installation does not flash the modem.  Flashing tools are installed separately.")
      ;; The mirror has no license grant; contents.xml identifies proprietary
      ;; Qualcomm material.  Do not assign the community firmware's licenses.
      (license #f))))

(define (pinephone-file name)
  (local-file
   (canonicalize-path
    (or (search-path %load-path (string-append "spartan/files/pinephone/" name))
        (error "Missing PinePhone channel asset" name)))
   (basename name)))

;; EFS recovery instructions from The Modem Distro / Biktorgj:
;; https://web.archive.org/web/20260720200810/https://themodemdistro.com/efs_recovery
;; The page's text also survives in the archived app.f3673af4.js (see the
;; bundled README.org).  This addresses an EG25-G left offline with no IMEI
;; after an incompatible firmware upgrade/downgrade, not ordinary flashing.
;;
;; 1. Install this package and fastboot.  Change to its payload directory:
;;      cd "$(guix build pinephone-modem-efs-recovery)/share/pinephone-modem-efs-recovery"
;;    This replaces downloading and unpacking upstream's efs_recovery.tar.gz.
;; 2. Enter the modem's fastboot mode (see docs/pinephone.org).  Run the commands
;;    with permission to access the modem, with only that fastboot device attached.
;; 3. If already running the custom firmware, cancel its boot timeout:
;;      fastboot oem stay
;; 4. Flash and boot the supplied custom bootloader, then cancel its timeout:
;;      fastboot flash aboot appsboot.mbn && fastboot reboot && fastboot oem stay
;; 5. Flash the placeholder sys_rev image:
;;      fastboot flash sys_rev sys_rev.bin
;; 6. Restore the ORIGINAL IMEI printed on the modem's RF shield:
;;      fastboot oem fix_imei <original-IMEI>
;;    Upstream shows 12345678901234 as an example; substitute the device's own
;;    number, not that example.  The bootloader handles the CRC/EFS update.
;; 7. Resume booting:
;;      fastboot continue
;;
;; The placeholder deliberately overwrites sys_rev.  These are manual recovery
;; commands; package installation and Guix generation rollback do not run them.
(define pinephone-modem-efs-recovery
  (package
    (name "pinephone-modem-efs-recovery")
    ;; Date of the preserved snapshot, not an upstream release number.
    (version "2026.07.20")
    (source (pinephone-file "efs_recovery.tar.gz"))
    (build-system copy-build-system)
    (arguments
     (list
      #:strip-binaries? #f
      #:validate-runpath? #f
      #:install-plan
      #~'(("appsboot.mbn" "share/pinephone-modem-efs-recovery/")
          ("sys_rev.bin" "share/pinephone-modem-efs-recovery/")
          (#$(pinephone-file "README.org")
           "share/doc/pinephone-modem-efs-recovery/README.org"))
      #:phases
      #~(modify-phases %standard-phases
          (add-before 'unpack 'verify-archive
            (lambda* (#:key source #:allow-other-keys)
              (call-with-output-file "archive.sha256"
                (lambda (port)
                  (format port "223b6158bbf55ad803f6080b4e84958945b8e0f65fea5db2693b6b9f7973ea60  ~a~%"
                          source)))
              (invoke "sha256sum" "--check" "archive.sha256")))
          (add-after 'install 'verify-installed-payloads
            (lambda _
              (for-each
               (lambda (file)
                 (invoke "cmp" file
                         (string-append #$output
                                        "/share/pinephone-modem-efs-recovery/" file)))
               '("appsboot.mbn" "sys_rev.bin")))))))
    (home-page "https://themodemdistro.com/efs_recovery")
    (synopsis "Archived EG25-G modem EFS recovery images")
    (description
     "This package preserves The Modem Distro's custom bootloader and placeholder
sys_rev image for manually recovering an EG25-G modem left offline with no IMEI
after an incompatible firmware change.  The original archive is bundled with
the channel, and the installed images are byte-for-byte copies.  Installing this
optional package does not flash the modem or change its identity; the recovery
procedure restores the device's original IMEI using fastboot.")
    ;; The standalone archive has no license or identifiable source revision.
    (license #f)))
