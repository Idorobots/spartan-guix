;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Optional DS3231 RTC kernel variants for Raspberry Pi boards.  The helper
;;; in (spartan system rtc) selects these only when a host opts in.

(define-module (spartan packages rtc)
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module ((nongnu packages linux) #:select (linux-arm64-generic))
  #:use-module (spartan packages raspberrypi)
  #:export (linux-rpi2-ds3231
            linux-arm64-generic-ds3231))

(define %ds3231-kernel-config
  '("CONFIG_I2C_BCM2835=y"
    "CONFIG_RTC_DRV_DS1307=y"
    "CONFIG_RTC_HCTOSYS=y"
    "CONFIG_RTC_HCTOSYS_DEVICE=\"rtc0\""
    "CONFIG_RTC_SYSTOHC=y"))

(define (spartan-patch name)
  (local-file
   (canonicalize-path
    (or (search-path %load-path (string-append "spartan/patches/" name))
        (error "Missing Spartan Guix patch" name)))
   name))

(define (ds3231-kernel base name)
  (let* ((source (package-source base))
         (patch (spartan-patch "linux-ds3231-rtc.patch")))
    (package
      (inherit base)
      (name name)
      (source
       (origin
         (inherit source)
         (patches (append (origin-patches source) (list patch)))))
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:phases phases)
          #~(modify-phases #$phases
              (add-after 'configure 'enable-ds3231-rtc
                (lambda _
                  (use-modules (ice-9 textual-ports))
                  (let ((port (open-file ".config" "a")))
                    (for-each (lambda (line)
                                (display line port)
                                (newline port))
                              '#$%ds3231-kernel-config)
                    (close-port port))
                  (invoke "make" "oldconfig")
                  (let ((config (call-with-input-file ".config"
                                  get-string-all)))
                    (for-each
                     (lambda (line)
                       (unless (string-contains config line)
                         (error "Required DS3231 RTC kernel option changed"
                                line)))
                     '#$%ds3231-kernel-config)))))))))))

(define linux-rpi2-ds3231
  (ds3231-kernel linux-rpi2 "linux-rpi2-ds3231"))

(define linux-arm64-generic-ds3231
  (ds3231-kernel linux-arm64-generic "linux-arm64-generic-ds3231"))
