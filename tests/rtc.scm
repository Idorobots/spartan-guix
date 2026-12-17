(use-modules (gnu bootloader)
             (gnu image)
             (gnu services)
             (gnu services linux)
             (gnu system)
             (gnu system image)
             (gnu system images raspberrypi)
             (guix build utils)
             (guix derivations)
             (guix gexp)
             (guix monads)
             (guix packages)
             (guix store)
             (ice-9 textual-ports)
             (spartan system displays)
             (spartan system rtc)
             (srfi srfi-64))

(test-begin "rtc")
(define runner (test-runner-current))

(define (bootloader os)
  (bootloader-configuration-bootloader (operating-system-bootloader os)))

(define (bootloader-name-of os)
  (bootloader-name (bootloader os)))

(define (kernel-name os)
  (package-name (operating-system-kernel os)))

(test-equal "barebones hosts do not opt into DS3231 by default"
  '(u-boot-rpi-2 u-boot-rpi-arm64)
  (map bootloader-name-of
       (list rpi2-barebones-os rpi4-barebones-os)))

(define rpi2-os (with-ds3231-rtc rpi2-barebones-os))
(define rpi4-os (with-ds3231-rtc rpi4-barebones-os))

(test-equal "Raspberry Pi hosts select the DS3231 overlay bootloader"
  '(u-boot-rpi-2-ds3231 u-boot-rpi-arm64-ds3231)
  (map bootloader-name-of (list rpi2-os rpi4-os)))

(test-equal "overlay integration leaves the stock kernels unchanged"
  '("linux-rpi2" "linux-arm64-generic")
  (list (kernel-name rpi2-os) (kernel-name rpi4-os)))

(test-assert "helper preserves unrelated host configuration"
  (and (eq? (operating-system-host-name rpi4-os)
            (operating-system-host-name rpi4-barebones-os))
       (eq? (operating-system-kernel rpi4-os)
            (operating-system-kernel rpi4-barebones-os))
       (eq? (operating-system-packages rpi4-os)
            (operating-system-packages rpi4-barebones-os))))

(test-assert "overlay bootloaders use the firmware device tree"
  (and (not (bootloader-configuration-device-tree-support?
             (operating-system-bootloader rpi4-os)))
       (not (bootloader-configuration-device-tree-support?
             (operating-system-bootloader rpi2-os)))
       (bootloader-configuration-device-tree-support?
        (operating-system-bootloader rpi4-barebones-os))))

(test-assert "Pi 3/4 module loader loads the overlay drivers"
  (let ((modules (service-value
                  (fold-services (operating-system-services rpi4-os)
                                 #:target-type kernel-module-loader-service-type))))
    (and (member "i2c-bcm2835" modules)
         (member "rtc-ds1307" modules))))

(test-assert "helper is idempotent"
  (and (eq? (operating-system-bootloader (with-ds3231-rtc rpi2-os))
            (operating-system-bootloader rpi2-os))
       (eq? (operating-system-bootloader (with-ds3231-rtc rpi4-os))
            (operating-system-bootloader rpi4-os))))

(test-assert "image conversion retains the DS3231 overlay bootloader"
  (let ((converted
         (operating-system-for-image
          (os->image rpi4-os #:type rpi4-image-type))))
    (eq? 'u-boot-rpi-arm64-ds3231 (bootloader-name-of converted))))

(test-assert "Seeed display and DS3231 helpers compose in either order"
  (let ((display-first
         (with-ds3231-rtc
          (with-seeedstudio-7inch-hdmi-display rpi4-barebones-os)))
        (rtc-first
         (with-seeedstudio-7inch-hdmi-display
          (with-ds3231-rtc rpi4-barebones-os))))
    (and (eq? 'u-boot-rpi-arm64-seeedstudio-7inch-ds3231
              (bootloader-name-of display-first))
         (eq? (bootloader-name-of display-first)
              (bootloader-name-of rtc-first)))))

(test-error "non-Pi 2/3/4 bootloaders are rejected" #t
  (with-ds3231-rtc rpi5-barebones-os))

(with-store store
  (let* ((package (bootloader-package (bootloader rpi4-os)))
         (drv (run-with-store store (lower-object package)))
         (output (derivation->output-path drv))
         (config (string-append output "/config.txt"))
         (fragment (string-append output "/ds3231-rtc.txt")))
    (build-derivations store (list drv))
    (test-assert "bootloader includes the overlay-capable U-Boot"
      (file-exists? (string-append output "/u-boot.bin")))
    (test-assert "bootloader config includes the DS3231 firmware overlay"
      (let ((text (call-with-input-file config get-string-all)))
        (string-suffix? "\n[all]\ninclude ds3231-rtc.txt\n" text)))
    (test-equal "DS3231 fragment enables I2C1 and loads the RTC overlay"
      "dtparam=i2c_arm=on\ndtoverlay=i2c-rtc,ds3231\n"
      (call-with-input-file fragment get-string-all))))

(test-end "rtc")
(exit (zero? (test-runner-fail-count runner)))
