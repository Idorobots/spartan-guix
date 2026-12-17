(define-module (gnu system images parallella)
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
  #:use-module (gnu system shadow)
  #:use-module (gnu system image)
  #:use-module (guix gexp)
  #:use-module (guix platforms arm)
  #:use-module (spartan bootloader parallella)
  #:use-module (spartan packages build-fixes)
  #:use-module (spartan packages firmware)
  #:use-module (spartan packages parallella)
  #:use-module (spartan services file-systems)
  #:use-module (spartan system build-policy)
  #:use-module (spartan system image)
  #:export (%parallella-build-policy
            parallella-barebones-os parallella-headless-barebones-os
            parallella-image-type parallella-headless-image-type
            parallella-barebones-raw-image parallella-headless-barebones-raw-image))

(define %parallella-build-policy
  (make-build-policy
   #:system "armhf-linux"
   #:forced-package-transform armhf-guile-time-transform
   #:package-transform armhf-package-transform
   #:mixed-packages (list guile-3.0 guile-3.0-latest shepherd-0.10 shepherd-1.0
                          guile-ssh guile-readline sudo linux-parallella
                          linux-firmware-uncompressed
                          parallella-bitstream-hdmi-7010
                          parallella-bitstream-headless-7010)))

(define %parallella-root-file-system
  (file-system
    (device (file-system-label "Guix"))
    (mount-point "/")
    (type "ext4")))

(define %parallella-boot-file-system
  (file-system
    (device (file-system-label "PARABOOT"))
    (mount-point "/boot/firmware")
    (type "vfat")))

(define parallella-barebones-os-base
  (operating-system
    (host-name "parallella")
    (timezone "Etc/UTC")
    (locale "en_US.utf8")
    (kernel linux-parallella)
    (kernel-arguments
     (append '("console=ttyPS0,115200" "console=tty1" "cma=64M")
             %default-kernel-arguments))
    ;; Storage drivers are built in. Reserve Epiphany RAM in the board DT,
    ;; rather than reducing Linux's entire RAM map with a mem= argument.
    (initrd-modules '())
    (firmware (cons linux-firmware-uncompressed %base-firmware))
    (packages %base-packages)
    (groups (cons (user-group (name "epiphany") (system? #t)) %base-groups))
    (bootloader
     (bootloader-configuration
       (bootloader u-boot-parallella-bootloader)
       (targets '("/boot/firmware"))))
    (file-systems
     (append (list %parallella-root-file-system %parallella-boot-file-system)
             %base-file-systems))
    (services
     (cons*
      (service dhcpcd-service-type)
      (service ntp-service-type)
      (service resize-file-system-service-type
               (resize-file-system-configuration (file-system %parallella-root-file-system)))
      (udev-rules-service
       'epiphany
       (udev-rule "60-epiphany.rules"
                  "SUBSYSTEM==\"epiphany\", GROUP=\"epiphany\", MODE=\"0660\"\n"))
      (modify-services %base-services
        (guix-service-type config =>
          (let ((guix (guix-configuration-guix config)))
            (guix-configuration
              (inherit config)
              (authorized-keys
               (list (file-append guix "/share/guix/berlin.guix.gnu.org.pub")
                     (file-append guix "/share/guix/bordeaux.guix.gnu.org.pub")))))))))))

(define parallella-barebones-os
  (with-build-policy parallella-barebones-os-base %parallella-build-policy))

(define parallella-headless-barebones-os
  (with-build-policy
   (operating-system
     (inherit parallella-barebones-os-base)
     (bootloader
      (bootloader-configuration
        (inherit (operating-system-bootloader parallella-barebones-os-base))
        (bootloader u-boot-parallella-headless-bootloader))))
   %parallella-build-policy))

(define initialize-parallella-boot-partition
  #~(lambda* (root #:key bootloader-package #:allow-other-keys)
      (#$install-parallella-boot-files bootloader-package root)))

(define (with-parallella-bootloader os loader)
  (operating-system
    (inherit os)
    (bootloader
     (bootloader-configuration
       (inherit (operating-system-bootloader os))
       (bootloader loader)))))

(define parallella-image-type
  (image-type
    (name 'parallella-raw)
    (constructor
     (lambda (os)
       (image
         (name 'parallella-raw)
         (format 'disk-image)
         (platform armv7-linux)
         (operating-system (with-parallella-bootloader os u-boot-parallella-bootloader))
         (partition-table-type 'mbr)
         (volatile-root? #f)
         (partitions
          (list
           (partition
             (size (* 64 (expt 2 20)))
             (offset root-offset)
             (label "PARABOOT")
             (file-system "fat32")
             (initializer initialize-parallella-boot-partition))
           (partition (inherit root-partition) (label "Guix")))))))))

(define parallella-headless-image-type
  (image-type
    (name 'parallella-headless-raw)
    (constructor
     (lambda (os)
       (image
         (inherit (os->image os #:type parallella-image-type))
         (operating-system
          (with-parallella-bootloader os u-boot-parallella-headless-bootloader))
         (name 'parallella-headless-raw))))))

(define parallella-barebones-raw-image
  (image
    (inherit (os->image parallella-barebones-os #:type parallella-image-type))
    (name 'parallella-barebones-raw-image)))

(define parallella-headless-barebones-raw-image
  (image
    (inherit (os->image parallella-headless-barebones-os #:type parallella-headless-image-type))
    (name 'parallella-headless-barebones-raw-image)))

parallella-barebones-raw-image
