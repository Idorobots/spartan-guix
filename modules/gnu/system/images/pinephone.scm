(define-module (gnu system images pinephone)
  #:use-module (gnu bootloader)
  #:use-module (gnu image)
  #:use-module ((gnu packages admin) #:select (shepherd-0.10 shepherd-1.0 sudo))
  #:use-module ((gnu packages guile) #:select (guile-3.0 guile-3.0-latest guile-readline))
  #:use-module ((gnu packages ssh) #:select (guile-ssh))
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services dbus)
  #:use-module (gnu services desktop)
  #:use-module (gnu services networking)
  #:use-module (gnu system)
  #:use-module (gnu system file-systems)
  #:use-module (gnu system keyboard)
  #:use-module ((guix config) #:select (%system))
  #:use-module (guix gexp)
  #:use-module (guix platforms arm)
  #:use-module (nongnu packages firmware)
  #:use-module (nongnu packages linux)
  #:use-module (spartan bootloader pinephone)
  #:use-module (spartan packages build-fixes)
  #:use-module (spartan packages mobile-broadband)
  #:use-module (spartan packages pinephone)
  #:use-module (spartan services file-systems)
  #:use-module (spartan services pinephone)
  #:use-module (spartan system build-policy)
  #:use-module (spartan system image)
  #:use-module (gnu system image)
  #:export (make-pinephone-build-policy %pinephone-build-policy %pinephone-root-file-system
            pinephone-barebones-os pinephone-image-type pinephone-barebones-raw-image))

(define* (make-pinephone-build-policy #:key (build-system %system)
                                      (mixed-packages '())
                                      (package-transform (lambda (p system) p)))
  "Extend the PinePhone's mixed roots and fallback fixes for a host.
The Cortex-A53 Guile fix is always applied before native substitute selection."
  (make-build-policy
   #:system "aarch64-linux"
   #:build-system build-system
   #:package-transform
   (lambda (p destination)
     (package-transform (aarch64-package-transform p destination) destination))
   #:forced-package-transform aarch64-cortex-a53-guile-transform
   #:mixed-packages (append (list guile-3.0 guile-3.0-latest shepherd-0.10 shepherd-1.0
                                 guile-ssh guile-readline sudo linux-pinephone
                                 u-boot-pinephone realtek-firmware anx7688-firmware)
                           mixed-packages)))

(define %pinephone-build-policy (make-pinephone-build-policy))

(define %pinephone-root-file-system
  (file-system
    (device (file-system-label "Guix"))
    (mount-point "/")
    (type "ext4")))

(define pinephone-barebones-os-base
  (operating-system
    (host-name "pinephone")
    (timezone "Etc/UTC")
    (locale "en_US.utf8")
    (keyboard-layout (keyboard-layout "us" #:model "ppkb"
                                     #:options '("lv3:ralt_switch")))
    (kernel linux-pinephone)
    (kernel-arguments (append '("console=tty0" "console=ttyS0,115200")
                              %default-kernel-arguments))
    ;; SD/eMMC and ext4 are built in; radio, USB and GPU modules load via udev.
    (initrd-modules '())
    (firmware (cons* realtek-firmware anx7688-firmware %base-firmware))
    (packages %base-packages)
    (bootloader
     (bootloader-configuration
       (bootloader u-boot-pinephone-bootloader)
       (targets '("/dev/mmcblk0"))))
    (file-systems (cons %pinephone-root-file-system %base-file-systems))
    (services
     (cons*
      (service dbus-root-service-type)
      (service polkit-service-type)
      (service elogind-service-type)
      (service wpa-supplicant-service-type)
      (service network-manager-service-type)
      (service modem-manager-service-type
               (modem-manager-configuration (modem-manager modem-manager-next)))
      (service eg25-manager-service-type)
      (service ntp-service-type)
      (service resize-file-system-service-type
               (resize-file-system-configuration (file-system %pinephone-root-file-system)))
      (modify-services %base-services
        (guix-service-type config =>
          (let ((guix (guix-configuration-guix config)))
            (guix-configuration
              (inherit config)
              (authorized-keys
               (list (file-append guix "/share/guix/berlin.guix.gnu.org.pub")
                     (file-append guix "/share/guix/bordeaux.guix.gnu.org.pub")))))))))))

(define pinephone-barebones-os
  (with-build-policy pinephone-barebones-os-base %pinephone-build-policy))

(define pinephone-image-type
  (image-type
    (name 'pinephone-raw)
    (constructor
     (lambda (os)
       (image
         (name 'pinephone-raw)
         (format 'disk-image)
         (platform aarch64-linux)
         (operating-system os)
         (partition-table-type 'mbr)
         (volatile-root? #f)
         (partitions
          (list (partition
                  (inherit root-partition)
                  (label "Guix")
                  (offset (* 4 1024 1024))))))))))

(define pinephone-barebones-raw-image
  (image
    (inherit (os->image pinephone-barebones-os #:type pinephone-image-type))
    (name 'pinephone-barebones-raw-image)))

pinephone-barebones-raw-image
