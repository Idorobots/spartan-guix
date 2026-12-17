;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Opt-in DS3231 hardware RTC integration for Raspberry Pi boards using the
;;; firmware I2C/RTC device-tree overlay.

(define-module (spartan system rtc)
  #:use-module (gnu bootloader)
  #:use-module (gnu packages bootloaders)
  #:use-module (gnu services)
  #:use-module (gnu services linux)
  #:use-module (gnu system)
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:export (with-ds3231-rtc))

(define %ds3231-overlay-file "ds3231-rtc.txt")

(define %ds3231-overlay
  (plain-file %ds3231-overlay-file
              "dtparam=i2c_arm=on\ndtoverlay=i2c-rtc,ds3231\n"))

(define (supported-ds3231-bootloader? name)
  (memq name
        '(u-boot-rpi-2 u-boot-rpi-arm64
          u-boot-rpi-arm64-seeedstudio-7inch
          u-boot-rpi-2-ds3231 u-boot-rpi-arm64-ds3231
          u-boot-rpi-arm64-seeedstudio-7inch-ds3231)))

(define (ds3231-bootloader base)
  (define (overlay files entries)
    (directory-union "rpi-ds3231-boot-files"
      (list (file-union "rpi-ds3231-config" entries) files)
      #:resolve-collision 'first))

  (define (append-config name uboot)
    (let* ((files (bootloader-package base))
           (config
            (computed-file "config.txt"
              #~(begin
                  (use-modules (ice-9 textual-ports))
                  (call-with-output-file #$output
                    (lambda (port)
                      (display
                       (call-with-input-file
                           #$(file-append files "/config.txt")
                         get-string-all)
                       port)
                      (format port "~%[all]~%include ~a~%"
                              #$%ds3231-overlay-file)))))))
      (bootloader
        (inherit base)
        (name name)
        (package
         (overlay files
                  (list (list "config.txt" config)
                        (list "u-boot.bin" (file-append uboot "/u-boot.bin"))
                        (list %ds3231-overlay-file %ds3231-overlay)))))))

  (case (bootloader-name base)
    ((u-boot-rpi-2)
     (append-config 'u-boot-rpi-2-ds3231 u-boot-rpi-2-efi-bin))
    ((u-boot-rpi-arm64)
     (append-config 'u-boot-rpi-arm64-ds3231 u-boot-rpi-arm64-efi-bin))
    ((u-boot-rpi-arm64-seeedstudio-7inch)
     (append-config 'u-boot-rpi-arm64-seeedstudio-7inch-ds3231
                    u-boot-rpi-arm64-efi-bin))
    ((u-boot-rpi-2-ds3231 u-boot-rpi-arm64-ds3231
      u-boot-rpi-arm64-seeedstudio-7inch-ds3231)
     base)
    (else
     (error "with-ds3231-rtc supports Pi 2, Pi 3 and Pi 4 bootloaders only"
            (bootloader-name base)))))

(define (arm64-generic-kernel? os)
  (string-prefix? "linux-arm64-generic"
                  (package-name (operating-system-kernel os))))

(define (with-ds3231-rtc os)
  "Return OS configured to attach a DS3231 RTC on the Raspberry Pi I2C1 bus.
The firmware overlay enables I2C1 and adds the DS3231 node at address 0x68 so
Linux can restore the clock from the RTC during boot. Pi 3/4 kernels also load
their I2C and RTC driver modules through the kernel module loader. Apply this
helper before attaching a board build policy."
  (let* ((configuration (operating-system-bootloader os))
         (base (bootloader-configuration-bootloader configuration)))
    (unless (supported-ds3231-bootloader? (bootloader-name base))
      (error "with-ds3231-rtc supports Pi 2, Pi 3 and Pi 4 bootloaders only"))
    (if (memq (bootloader-name base)
              '(u-boot-rpi-2-ds3231 u-boot-rpi-arm64-ds3231
                u-boot-rpi-arm64-seeedstudio-7inch-ds3231))
        os
        (operating-system
          (inherit os)
          (bootloader
           (bootloader-configuration
             (inherit configuration)
             ;; EFI U-Boot keeps the firmware-provided DTB with its overlays.
             (device-tree-support? #f)
             (bootloader (ds3231-bootloader base))))
          (services
           (if (arm64-generic-kernel? os)
               (cons (simple-service
                      'ds3231-rtc-modules
                      kernel-module-loader-service-type
                      '("i2c-bcm2835" "rtc-ds1307"))
                     (operating-system-user-services os))
               (operating-system-user-services os)))))))
