;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Opt-in DS3231 hardware RTC integration for Raspberry Pi kernels.

(define-module (spartan system rtc)
  #:use-module (gnu bootloader)
  #:use-module (gnu system)
  #:use-module (guix packages)
  #:use-module (spartan packages rtc)
  #:export (with-ds3231-rtc))

(define (ds3231-bootloader? os)
  (memq (bootloader-name
         (bootloader-configuration-bootloader
          (operating-system-bootloader os)))
        '(u-boot-rpi-2 u-boot-rpi-arm64
          u-boot-rpi-arm64-seeedstudio-7inch)))

(define (ds3231-kernel kernel)
  (let ((name (package-name kernel)))
    (cond
     ((or (string=? name "linux-rpi2")
          (string=? name "linux-rpi2-ds3231"))
      linux-rpi2-ds3231)
     ((or (string=? name "linux-arm64-generic")
          (string=? name "linux-arm64-generic-ds3231"))
      linux-arm64-generic-ds3231)
     (else
      (error "with-ds3231-rtc supports Raspberry Pi kernel variants only"
             name)))))

(define (with-ds3231-rtc os)
  "Return OS with a DS3231 RTC on Raspberry Pi I2C1 and rtc0-based boot restore.
The kernel builds the I2C controller and DS3231 driver in and exposes the RTC as
rtc0 so CONFIG_RTC_HCTOSYS restores the system clock before userspace starts.
Apply this helper before attaching a board build policy."
  (unless (ds3231-bootloader? os)
    (error "with-ds3231-rtc supports Pi 2, Pi 3 and Pi 4 bootloaders only"))
  (operating-system
    (inherit os)
    (kernel (ds3231-kernel (operating-system-kernel os)))))
