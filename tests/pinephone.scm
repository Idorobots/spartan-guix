(use-modules (gnu)
             (gnu image)
             (gnu services)
             (gnu services dbus)
             (gnu services desktop)
             (gnu services networking)
             (gnu services shepherd)
             (gnu services sound)
             (gnu system image)
             (gnu system images pinephone)
             (gnu system keyboard)
             (guix derivations)
             (guix gexp)
             (guix grafts)
             (guix monads)
             (guix packages)
             (guix platform)
             (guix store)
             (ice-9 textual-ports)
             (spartan bootloader pinephone)
             (spartan packages mobile-broadband)
             (spartan packages phosh)
             (spartan packages pinephone)
             (spartan services phosh)
             (spartan services pinephone)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "pinephone")

(define image-os (operating-system-for-image pinephone-barebones-raw-image))
(define systems (list pinephone-barebones-os image-os))
(define (profile os)
  (service-value (fold-services (operating-system-services os)
                               #:target-type profile-service-type)))
(define (count-kind os kind)
  (count (lambda (s) (eq? kind (service-kind s))) (operating-system-user-services os)))

(test-equal "PinePhone is an AArch64 image" "aarch64-linux"
  (platform-system (image-platform pinephone-barebones-raw-image)))

(test-assert "service graphs and Cortex-A53 policy survive image conversion"
  (every (lambda (os)
           (and (eq? %pinephone-build-policy (operating-system-build-policy os))
                (service? (fold-services (operating-system-services os))))) systems))

(test-assert "persistent root starts beyond the reserved raw bootstrap"
  (let ((partitions (image-partitions pinephone-barebones-raw-image)))
    (and (eq? 'mbr (image-partition-table-type pinephone-barebones-raw-image))
         (not (image-volatile-root? pinephone-barebones-raw-image))
         (= 1 (length partitions))
         (= (* 4 1024 1024) (partition-offset (car partitions)))
         (string=? "ext4" (partition-file-system (car partitions)))
         (string=? "Guix" (partition-label (car partitions))))))

(test-assert "barebones has one network owner, Wi-Fi and modem power management"
  (every (lambda (os)
           (and (zero? (count-kind os dhcpcd-service-type))
                (every (lambda (kind) (= 1 (count-kind os kind)))
                       (list network-manager-service-type wpa-supplicant-service-type
                             modem-manager-service-type eg25-manager-service-type
                             elogind-service-type ntp-service-type)))) systems))

(test-assert "desktop and firmware flasher are absent from barebones profiles"
  (every (lambda (os)
           (and (zero? (count-kind os greetd-service-type))
                (not (any (lambda (p)
                            (and (package? p)
                                 (member (package-name p)
                                         '("phosh" "phoc" "pipewire" "wireplumber"
                                           "pinephone-modem-firmware"
                                           "pinephone-modem-stock-firmware"
                                           "pinephone-modem-efs-recovery"))))
                          (profile os))))) systems))

(test-equal "keyboard XKB model is converted for the console" "ppkb"
  (keyboard-layout-model (operating-system-keyboard-layout pinephone-barebones-os)))

(define desktop (with-phosh pinephone-barebones-os))
(test-assert "phone applications and recovery firmware remain opt-in in all profiles"
  (every (lambda (os)
           (not (any (lambda (p)
                       (and (package? p)
                            (member (package-name p)
                                    '("chatty" "chatty-mobile" "calls" "calls-mobile"
                                      "gnome-contacts" "pinephone-modem-efs-recovery"
                                      "pinephone-modem-stock-firmware"))))
                     (profile os))))
         (cons desktop systems)))

(test-assert "optional Phosh composes a complete service graph without duplicates"
  (and (service? (fold-services (operating-system-services desktop)))
       (= 1 (count-kind desktop network-manager-service-type))
       (= 1 (count-kind desktop modem-manager-service-type))
       (= 1 (count-kind desktop elogind-service-type))
       (= 1 (count-kind desktop greetd-service-type))))

(test-assert "Phosh uses the updated Polkit and exposes the shell in its profile"
  (and (any (lambda (p) (and (package? p) (string=? "phosh" (package-name p))))
            (profile desktop))
       (let ((s (find (lambda (s) (eq? polkit-service-type (service-kind s)))
                      (operating-system-user-services desktop))))
         (string=? "polkit-next"
                   (package-name ((@@ (gnu services dbus) polkit-configuration-polkit)
                                  (service-value s)))))))

(test-assert "Phosh provides PipeWire and WirePlumber without a PulseAudio service"
  (and (zero? (count-kind desktop pulseaudio-service-type))
       (= 1 (count-kind desktop alsa-service-type))
       (= 1 (count-kind desktop rtkit-service-type))
       (every (lambda (name)
                (any (lambda (p) (and (package? p) (string=? name (package-name p))))
                     (profile desktop)))
              '("pipewire" "wireplumber"))
       (not (any (lambda (p) (and (package? p) (string=? "pulseaudio" (package-name p))))
                 (profile desktop)))))

(test-assert "Phosh migrates an existing PulseAudio service and preserves ALSA options"
  (let* ((old (operating-system
                (inherit pinephone-barebones-os)
                (services
                 (cons* (service pulseaudio-service-type)
                        (service alsa-service-type
                                 (alsa-configuration (options '("# host ALSA option"))))
                        (operating-system-user-services pinephone-barebones-os)))))
         (migrated (with-phosh old))
         (alsa (service-value (fold-services (operating-system-services migrated)
                                            #:target-type alsa-service-type))))
    (and (service? (fold-services (operating-system-services migrated)))
         (zero? (count-kind migrated pulseaudio-service-type))
         (member "# host ALSA option" (alsa-configuration-options alsa))
         (not (alsa-configuration-default-pcm alsa))
         (not (alsa-configuration-default-ctl alsa)))))

(test-assert "shared mobile-broadband and UI sources are external origins"
  (every (lambda (p) (origin? (package-source p)))
         (list linux-pinephone u-boot-pinephone crust-pinephone eg25-manager
               pinephone-modem-firmware pinephone-modem-stock-firmware
               phosh phoc phosh-session-manager gmobile-next feedbackd-next
               polkit-next libmbim-next libqmi-next modem-manager-next)))

(test-assert "PinePhone kernel carries the RTL8723CS SDIO reset and TX fixes"
  (let ((patches (filter-map (lambda (patch)
                               (and (local-file? patch)
                                    (local-file-name patch)))
                             (origin-patches (package-source linux-pinephone)))))
    (lset= string=? patches
           '("linux-rtw88-8703b-card-enable.patch"
             "linux-rtw88-8703b-lps-pci-only.patch"
             "linux-rtw88-tx-report-timeout.patch"))))

;; Exercise the real Extlinux generator: DTB, kernel, initrd and boot arguments
;; must stay paired for both the current and rollback system generations.
(define fixture (file-union "pinephone-test-kernel" '()))
(define (entry suffix)
  (menu-entry
    (label (string-append "Guix " suffix))
    (linux (file-append fixture (string-append "/" suffix "/Image")))
    (initrd (file-append fixture (string-append "/" suffix "/initrd")))
    (linux-arguments (list "console=ttyS0,115200" #~(string-append "--system=" #$suffix)))))

(with-store store
  (parameterize ((%graft? #f))
    (let* ((extension (car (service-type-extensions pinephone-camera-service-type)))
           (rule (car ((service-extension-compute extension) #f)))
           (drv (run-with-store store (lower-object rule))))
      (build-derivations store (list drv))
      (let ((text (call-with-input-file
                      (string-append (derivation->output-path drv)
                                     "/lib/udev/rules.d/90-pinephone-camera.rules")
                    get-string-all)))
        (test-assert "camera flash rule lowers with real helpers and group-only access"
          (every (lambda (fragment) (string-contains text fragment))
                 '("SUBSYSTEM==\"leds\"" "KERNEL==\"white:flash\""
                   "/bin/chgrp video /sys%p/flash_strobe"
                   "/bin/chmod 0660 /sys%p/flash_strobe")))))
    (let* ((keymap (keyboard-layout->console-keymap
                    (operating-system-keyboard-layout pinephone-barebones-os)))
           (drv (run-with-store store (lower-object keymap))))
      (build-derivations store (list drv))
      (test-assert "PinePhone keyboard model produces an actual console keymap"
        (string-contains (call-with-input-file (derivation->output-path drv) get-string-all)
                         "keycode")))
    (let* ((config (bootloader-configuration (bootloader u-boot-pinephone-bootloader)))
           (file ((bootloader-configuration-file-generator u-boot-pinephone-bootloader)
                  config (list (entry "current")) #:old-entries (list (entry "previous"))))
           (drv (run-with-store store (lower-object file))))
      (build-derivations store (list drv))
      (let ((text (call-with-input-file (derivation->output-path drv) get-string-all)))
        (test-assert "Extlinux pairs generation-specific DT directories and boot artifacts"
          (every (lambda (fragment) (string-contains text fragment))
                 '("/current/Image" "/previous/Image" "/current/initrd" "/previous/initrd"
                   "/current/lib/dtbs" "/previous/lib/dtbs" "--system=current" "--system=previous")))))
    (let* ((launcher (phosh-session))
           (drv (run-with-store store (lower-object launcher "x86_64-linux"))))
      ;; Lowering validates the runtime closure without building the desktop.
      (test-assert "session launcher lowers with its explicit package references" (derivation? drv)))))

(define runner (test-runner-current))
(test-end "pinephone")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
