;;; SPDX-License-Identifier: GPL-3.0-or-later
(define-module (spartan services time)
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services dbus)
  #:use-module (gnu services shepherd)
  #:use-module (gnu system shadow)
  #:use-module (gnu packages ntp)
  #:use-module (guix gexp)
  #:use-module (spartan packages time)
  #:export (mobile-time-service-type))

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
