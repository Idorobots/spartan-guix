(define-module (spartan services pinephone)
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services shepherd)
  #:use-module (gnu packages base)
  #:use-module (guix gexp)
  #:use-module (guix records)
  #:use-module (spartan packages pinephone)
  #:export (eg25-manager-configuration eg25-manager-configuration?
            eg25-manager-service-type pinephone-camera-service-type))

(define pinephone-camera-service-type
  (service-type
    (name 'pinephone-camera)
    (extensions
     (list
      (service-extension
       udev-service-type
       (const
        (list
         (file->udev-rule
          "90-pinephone-camera.rules"
          (mixed-text-file
           "90-pinephone-camera.rules"
           "ACTION==\"add|change\", SUBSYSTEM==\"leds\", KERNEL==\"white:flash\", "
           "TEST==\"flash_strobe\", RUN+=\"" (file-append coreutils "/bin/chgrp")
           " video /sys%p/flash_strobe\", RUN+=\"" (file-append coreutils "/bin/chmod")
           " 0660 /sys%p/flash_strobe\"\n")))))))
    (default-value #f)
    (description "Allow video-group camera users to control the PinePhone flash.")))

(define-record-type* <eg25-manager-configuration>
  eg25-manager-configuration make-eg25-manager-configuration
  eg25-manager-configuration?
  (package eg25-manager-package (default eg25-manager))
  ;; A file-like TOML override merged with upstream's hardware-specific data.
  (config-file eg25-manager-config-file (default #f)))

(define (eg25-manager-shepherd-services config)
  (let ((package (eg25-manager-package config))
        (file (eg25-manager-config-file config)))
    (list
     (shepherd-service
       (documentation "Manage the PinePhone EG25-G modem's power and sleep states.")
       (provision '(eg25-manager))
       (requirement '(user-processes udev dbus-system elogind))
       (start #~(make-forkexec-constructor
                  (list #$(file-append package "/bin/eg25-manager")
                        #$@(if file (list "--config" file) '()))
                  ;; Guix's libcurl honors these, but a system daemon does not
                  ;; source the login profile that sets them for users.
                  #:environment-variables
                  (cons* "SSL_CERT_DIR=/etc/ssl/certs"
                         "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt"
                         (default-environment-variables))
                  #:log-file "/var/log/eg25-manager.log"))
       ;; SIGTERM triggers the upstream modem shutdown sequence (up to 30s).
       (stop #~(make-kill-destructor #:grace-period 40))))))

(define eg25-manager-service-type
  (service-type
    (name 'eg25-manager)
    (extensions
     (list (service-extension shepherd-root-service-type eg25-manager-shepherd-services)
           (service-extension udev-service-type
                              (lambda (config) (list (eg25-manager-package config))))
           (service-extension profile-service-type
                              (lambda (config) (list (eg25-manager-package config))))))
    (default-value (eg25-manager-configuration))
    (description "Power sequencing and logind sleep coordination for the EG25-G modem.")))
