(use-modules (gnu image)
             (gnu system)
             (gnu system image)
             (gnu system images raspberrypi)
             (guix gexp)
             (guix packages)
             (spartan packages rtc)
             (spartan system build-policy)
             (spartan system rtc)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "rtc")
(define runner (test-runner-current))

(define (kernel-name os)
  (package-name (operating-system-kernel os)))

(test-equal "barebones hosts do not opt into DS3231 by default"
  '("linux-rpi2" "linux-arm64-generic" "linux-arm64-generic")
  (map kernel-name
       (list rpi2-barebones-os rpi3-barebones-os rpi4-barebones-os)))

(define rpi2-os (with-ds3231-rtc rpi2-barebones-os))
(define rpi4-os (with-ds3231-rtc rpi4-barebones-os))

(test-equal "Raspberry Pi hosts select the matching DS3231 kernel"
  '("linux-rpi2-ds3231" "linux-arm64-generic-ds3231")
  (list (kernel-name rpi2-os) (kernel-name rpi4-os)))

(test-assert "helper preserves unrelated host configuration"
  (and (eq? (operating-system-host-name rpi4-os)
            (operating-system-host-name rpi4-barebones-os))
       (eq? (operating-system-bootloader rpi4-os)
            (operating-system-bootloader rpi4-barebones-os))
       (eq? (operating-system-packages rpi4-os)
            (operating-system-packages rpi4-barebones-os))))

(test-assert "DS3231 kernel variants add the DTS patch"
  (every (lambda (base variant)
           (> (length (origin-patches (package-source variant)))
              (length (origin-patches (package-source base)))))
         (list (operating-system-kernel rpi2-barebones-os)
               (operating-system-kernel rpi4-barebones-os))
         (list (operating-system-kernel rpi2-os)
               (operating-system-kernel rpi4-os))))

(test-assert "DS3231 kernel variants force the RTC config"
  (every (lambda (os)
           (let* ((arguments (package-arguments (operating-system-kernel os)))
                  (phases (cadr (memq #:phases arguments)))
                  (text (object->string (gexp->approximate-sexp phases))))
             (and (string-contains text "CONFIG_I2C_BCM2835=y")
                  (string-contains text "CONFIG_RTC_DRV_DS1307=y")
                  (string-contains text "CONFIG_RTC_HCTOSYS=y")
                  (string-contains text "CONFIG_RTC_HCTOSYS_DEVICE=\\\"rtc0\\\"")
                  (string-contains text "CONFIG_RTC_SYSTOHC=y"))))
         (list rpi2-os rpi4-os)))

(test-assert "helper is idempotent"
  (and (eq? (operating-system-kernel (with-ds3231-rtc rpi2-os))
            (operating-system-kernel rpi2-os))
       (eq? (operating-system-kernel (with-ds3231-rtc rpi4-os))
            (operating-system-kernel rpi4-os))))

(test-assert "image conversion retains the DS3231 kernel"
  (let ((converted
         (operating-system-for-image
          (os->image rpi4-os #:type rpi4-image-type))))
    (string=? "linux-arm64-generic-ds3231" (kernel-name converted))))

(test-assert "board build policy retains the DS3231 kernel variant"
  (let ((os (with-build-policy
              (with-ds3231-rtc rpi4-barebones-os)
              (operating-system-build-policy rpi4-barebones-os))))
    (string=? "linux-arm64-generic-ds3231" (kernel-name os))))

(test-error "unsupported kernels are rejected" #t
  (with-ds3231-rtc
   (operating-system
     (inherit rpi4-barebones-os)
     (kernel (package (inherit (operating-system-kernel rpi4-barebones-os))
               (name "unsupported-kernel"))))))

(test-error "non-Pi 2/3/4 bootloaders are rejected" #t
  (with-ds3231-rtc rpi5-barebones-os))

(test-end "rtc")
(exit (zero? (test-runner-fail-count runner)))
