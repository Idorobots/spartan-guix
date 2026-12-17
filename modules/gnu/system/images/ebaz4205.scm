(define-module (gnu system images ebaz4205)
  #:use-module (gnu bootloader)
  #:use-module (gnu image)
  #:use-module ((gnu packages admin) #:select (shepherd-0.10 shepherd-1.0 sudo))
  #:use-module ((gnu packages guile) #:select (guile-3.0 guile-3.0-latest guile-readline))
  #:use-module ((gnu packages ssh) #:select (guile-ssh))
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services networking)
  #:use-module (gnu system)
  #:use-module (gnu system file-systems)
  #:use-module (gnu system image)
  #:use-module (guix gexp)
  #:use-module (guix platforms arm)
  #:use-module (spartan bootloader ebaz4205)
  #:use-module (spartan packages build-fixes)
  #:use-module (spartan packages ebaz4205)
  #:use-module ((spartan packages raspberrypi) #:select (linux-arm-generic))
  #:use-module (spartan services file-systems)
  #:use-module (spartan system build-policy)
  #:use-module (spartan system image)
  #:export (%ebaz4205-build-policy
            ebaz4205-barebones-os ebaz4205-with-crystal-barebones-os
            ebaz4205-image-type ebaz4205-with-crystal-image-type
            ebaz4205-barebones-raw-image ebaz4205-with-crystal-barebones-raw-image))

(define %ebaz4205-build-policy
  (make-build-policy
   #:system "armhf-linux"
   #:forced-package-transform armhf-guile-time-transform
   #:package-transform armhf-package-transform
   #:mixed-packages (list guile-3.0 guile-3.0-latest shepherd-0.10 shepherd-1.0
                          guile-ssh guile-readline sudo linux-arm-generic
                          u-boot-ebaz4205 u-boot-ebaz4205-with-crystal
                          ebaz4205-bitstream-no-crystal ebaz4205-bitstream-with-crystal)))

(define %ebaz4205-root-file-system
  (file-system
    (device (file-system-label "Guix"))
    (mount-point "/")
    (type "ext4")))

(define %ebaz4205-boot-file-system
  (file-system
    (device (file-system-label "EBAZBOOT"))
    (mount-point "/boot/firmware")
    (type "vfat")))

(define ebaz4205-barebones-os-base
  (operating-system
    (host-name "ebaz4205")
    (timezone "Etc/UTC")
    (locale "en_US.utf8")
    (kernel linux-arm-generic)
    (kernel-arguments (cons "console=ttyPS0,115200" %default-kernel-arguments))
    ;; Zynq SD, Ethernet and serial drivers are built into multi_v7_defconfig.
    (initrd-modules '())
    (packages %base-packages)
    (bootloader
     (bootloader-configuration
       (bootloader u-boot-ebaz4205-bootloader)
       (targets '("/boot/firmware"))))
    (file-systems
     (append (list %ebaz4205-root-file-system %ebaz4205-boot-file-system)
             %base-file-systems))
    (services
     (cons*
      (service dhcpcd-service-type)
      (service ntp-service-type)
      (service resize-file-system-service-type
               (resize-file-system-configuration (file-system %ebaz4205-root-file-system)))
      (modify-services %base-services
        (guix-service-type config =>
          (let ((guix (guix-configuration-guix config)))
            (guix-configuration
              (inherit config)
              (authorized-keys
               (list (file-append guix "/share/guix/berlin.guix.gnu.org.pub")
                     (file-append guix "/share/guix/bordeaux.guix.gnu.org.pub")))))))))))

(define ebaz4205-barebones-os
  (with-build-policy ebaz4205-barebones-os-base %ebaz4205-build-policy))

(define (with-ebaz4205-bootloader os loader)
  (operating-system
    (inherit os)
    (bootloader
     (bootloader-configuration
       (inherit (operating-system-bootloader os))
       (bootloader loader)))))

(define ebaz4205-with-crystal-barebones-os
  (with-build-policy
   (with-ebaz4205-bootloader ebaz4205-barebones-os-base
                           u-boot-ebaz4205-with-crystal-bootloader)
   %ebaz4205-build-policy))

(define initialize-ebaz4205-boot-partition
  #~(lambda* (root #:key bootloader-package #:allow-other-keys)
      (#$install-ebaz4205-boot-files bootloader-package root)))

(define ebaz4205-image-type
  (image-type
    (name 'ebaz4205-raw)
    (constructor
     (lambda (os)
       (image
         (name 'ebaz4205-raw)
         (format 'disk-image)
         (platform armv7-linux)
         (operating-system (with-ebaz4205-bootloader os u-boot-ebaz4205-bootloader))
         (partition-table-type 'mbr)
         (volatile-root? #f)
         (partitions
          (list
           (partition
             (size (* 64 (expt 2 20)))
             (offset root-offset)
             (label "EBAZBOOT")
             (file-system "fat32")
             (flags '(boot))
             (initializer initialize-ebaz4205-boot-partition))
           (partition (inherit root-partition) (label "Guix")))))))))

(define ebaz4205-with-crystal-image-type
  (image-type
    (name 'ebaz4205-with-crystal-raw)
    (constructor
     (lambda (os)
       (image
         (inherit (os->image os #:type ebaz4205-image-type))
         (name 'ebaz4205-with-crystal-raw)
         (operating-system
          (with-ebaz4205-bootloader os u-boot-ebaz4205-with-crystal-bootloader)))))))

(define ebaz4205-barebones-raw-image
  (image
    (inherit (os->image ebaz4205-barebones-os #:type ebaz4205-image-type))
    (name 'ebaz4205-barebones-raw-image)))

(define ebaz4205-with-crystal-barebones-raw-image
  (image
    (inherit (os->image ebaz4205-with-crystal-barebones-os
                        #:type ebaz4205-with-crystal-image-type))
    (name 'ebaz4205-with-crystal-barebones-raw-image)))

ebaz4205-barebones-raw-image
