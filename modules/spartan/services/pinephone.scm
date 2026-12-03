(define-module (spartan services pinephone)
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services shepherd)
  #:use-module (guix gexp)
  #:use-module (guix records)
  #:use-module (spartan packages pinephone)
  #:export (eg25-manager-configuration eg25-manager-configuration?
            eg25-manager-service-type))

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
