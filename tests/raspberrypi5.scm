(use-modules (gnu)
             (gnu bootloader u-boot)
             (gnu image)
             (gnu services networking)
             (gnu services ssh)
             (gnu system image)
             (gnu system images raspberrypi)
             (guix platform)
             (spartan bootloader raspberrypi)
             (spartan services file-systems)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "raspberrypi5")

(define image (os->image rpi5-barebones-os #:type rpi5-image-type))
(define systems (list rpi5-barebones-os (operating-system-for-image image)))

(define (service-of-type os type)
  (find (lambda (s) (eq? type (service-kind s)))
        (operating-system-user-services os)))

(test-equal "Pi 5 discovery selects a persistent AArch64 microSD image"
  '(rpi5-raw "aarch64-linux" mbr #f (("PIBOOT" "fat32") ("Guix" "ext4")))
  (list (image-type-name rpi5-image-type)
        (platform-system (image-platform image))
        (image-partition-table-type image)
        (image-volatile-root? image)
        (map (lambda (p) (list (partition-label p) (partition-file-system p)))
             (image-partitions image))))

(test-assert "Pi 5 boot selection and native-first policy survive image conversion"
  (every
   (lambda (os)
     (let* ((config (operating-system-bootloader os))
            (bootloader (bootloader-configuration-bootloader config)))
       (and (eq? bootloader u-boot-rpi-5-bootloader)
            (eq? (bootloader-configuration-file-generator bootloader)
                 (bootloader-configuration-file-generator u-boot-bootloader))
            (not (bootloader-disk-image-installer bootloader))
            (equal? '("/boot/firmware") (bootloader-configuration-targets config))
            (eq? %rpi5-build-policy (operating-system-build-policy os)))))
   systems))

(test-assert "minimal systems resolve DHCP, NTP and root growth without host credentials"
  (every
   (lambda (os)
     (and (service-of-type os dhcpcd-service-type)
          (service-of-type os ntp-service-type)
          (service-of-type os resize-file-system-service-type)
          (not (service-of-type os openssh-service-type))
          (not (service-of-type os wpa-supplicant-service-type))
          (service? (fold-services (operating-system-services os)))))
   systems))

(define runner (test-runner-current))
(test-end "raspberrypi5")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
