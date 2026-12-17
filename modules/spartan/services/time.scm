;;; SPDX-License-Identifier: GPL-3.0-or-later
(define-module (spartan services time)
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services dbus)
  #:use-module (gnu services shepherd)
  #:use-module (gnu system shadow)
  #:use-module (gnu packages base)
  #:use-module (gnu packages guile)
  #:use-module (gnu packages ntp)
  #:use-module (guix gexp)
  #:use-module (guix records)
  #:use-module (spartan packages time)
  #:use-module (srfi srfi-1)
  #:export (mobile-time-service-type
            last-good-clock-service-type
            last-good-clock-configuration
            last-good-clock-configuration?
            last-good-clock-configuration-file
            last-good-clock-configuration-schedule
            last-good-clock-program))

(define %chrony-config
  (plain-file "chrony.conf"
              "pool 2.guix.pool.ntp.org iburst maxsources 4
driftfile /var/lib/chrony/drift
dumpdir /var/lib/chrony
pidfile /run/chrony/chronyd.pid
makestep 1.0 -1
rtcsync
bindcmdaddress /run/chrony/chronyd.sock
cmdport 0
port 0
"))

(define mobile-time-service-type
  (service-type
   (name 'mobile-time)
   (extensions
    (list
     (service-extension account-service-type
       (const (list (user-group (name "chrony") (system? #t))
                    (user-account (name "chrony") (group "chrony")
                                  (system? #t) (home-directory "/var/lib/chrony")
                                  (shell "/run/current-system/profile/sbin/nologin")))))
     (service-extension activation-service-type
       (const #~(begin
                  (use-modules (guix build utils))
                  (for-each
                   (lambda (path)
                     (mkdir-p path)
                     (chmod path #o750)
                     (chown path (passwd:uid (getpw "chrony"))
                            (group:gid (getgr "chrony"))))
                   '("/var/lib/chrony" "/run/chrony")))))
     (service-extension shepherd-root-service-type
       (const
        (list
         (shepherd-service
          (provision '(chronyd))
          ;; Chrony retries DNS and sources after offline boot and resume.
          (requirement '(user-processes))
          (documentation "Synchronize time across intermittent mobile connections.")
          (start #~(make-forkexec-constructor
                    (list #$(file-append chrony "/sbin/chronyd") "-n" "-f" #$%chrony-config)
                    #:log-file "/var/log/chronyd.log"))
          (stop #~(make-kill-destructor)))
         (shepherd-service
          (provision '(timedated))
          (requirement '(user-processes dbus-system))
          (documentation "Expose Date and Time settings over D-Bus.")
          (start #~(make-forkexec-constructor
                    (list #$(file-append shepherd-timedated "/libexec/openrc-settingsd"))
                    #:log-file "/var/log/timedated.log"))
          (stop #~(make-kill-destructor))))))
     (service-extension dbus-root-service-type (const (list shepherd-timedated)))
     (service-extension polkit-service-type (const (list shepherd-timedated)))
     (service-extension profile-service-type (const (list chrony)))))
   (default-value #f)
   (description "Run Chrony and a Shepherd-backed timedate1 desktop interface.")))

(define %last-good-clock-file "/var/lib/last-good-clock")
(define %last-good-clock-schedule "*/5 * * * *")

(define-record-type* <last-good-clock-configuration>
  last-good-clock-configuration make-last-good-clock-configuration
  last-good-clock-configuration?
  (file last-good-clock-configuration-file (default %last-good-clock-file))
  (schedule last-good-clock-configuration-schedule
            (default %last-good-clock-schedule)))

(define (runtime-file-path? value)
  (and (string? value)
       (string-prefix? "/" value)
       (not (string=? value "/"))
       (not (string=? value "/gnu/store"))
       (not (string-prefix? "/gnu/store/" value))
       (every (lambda (part) (not (member part '("" "." ".."))))
              (cdr (string-split value #\/)))))

(define (validate-last-good-clock-configuration config)
  (let ((file (last-good-clock-configuration-file config))
        (schedule (last-good-clock-configuration-schedule config)))
    (unless (runtime-file-path? file)
      (error "last-good-clock file must be an absolute runtime path outside /gnu/store"
             file))
    (unless (and (string? schedule)
                 (not (string-null? schedule))
                 (not (string-index schedule #\newline)))
      (error "last-good-clock schedule must be a nonempty cron string" schedule))))

(define (last-good-clock-program config)
  "Return the executable that restores or saves the last good clock time."
  (validate-last-good-clock-configuration config)
  (let ((file (last-good-clock-configuration-file config)))
    (program-file
     "last-good-clock"
     #~(begin
         (use-modules (ice-9 match))
         (define file #$file)
         (define (saved-time)
           (catch #t
             (lambda ()
               (and (file-exists? file)
                    (stat:mtime (stat file))))
             (lambda _ #f)))
         (define now (current-time))
         (match (command-line)
           ((_ "restore")
            (let ((saved (saved-time)))
              (when (and saved (> saved now))
                (system* #$(file-append coreutils "/bin/date")
                         "--set" (string-append "@" (number->string saved))))))
           ((_ "update")
            (let ((saved (saved-time)))
              (when (or (not saved) (> now saved))
                (system* #$(file-append coreutils "/bin/touch") file))))
           (_
            (error "Usage: last-good-clock restore|update"))))
     #:guile guile-3.0-latest)))

(define (last-good-clock-boot-gexp config)
  (let ((program (last-good-clock-program config)))
    #~(system* #$program "restore")))

(define (last-good-clock-shepherd-services config)
  (let ((program (last-good-clock-program config)))
    (list
     (shepherd-timer '(last-good-clock)
                     (last-good-clock-configuration-schedule config)
                     #~(#$program "update")
                     #:requirement '(user-processes)
                     #:documentation
                     "Save the current clock time for the next boot."))))

(define last-good-clock-service-type
  (service-type
   (name 'last-good-clock)
   (extensions
    (list
     (service-extension boot-service-type last-good-clock-boot-gexp)
     (service-extension shepherd-root-service-type
                        last-good-clock-shepherd-services)))
   (default-value (last-good-clock-configuration))
   (description "Restore a saved clock timestamp at boot on boards without an
RTC, before NTP can step the clock from the Unix epoch, and periodically save
the current time.")))
