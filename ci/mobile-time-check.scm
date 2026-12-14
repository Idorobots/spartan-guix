;; Private Shepherd and private D-Bus; never change the builder's clock.
(use-modules (gnu packages admin) (gnu packages base) (gnu packages glib)
             (gnu packages gtk) (gnu packages python) (gnu packages python-xyz)
             (gnu packages ntp)
             (guix gexp) (guix packages) (guix utils)
             (spartan packages time) (spartan services time))

(define directory "/tmp/mobile-time-check")
(define control (timedated-ntp-control (string-append directory "/socket")))
(define daemon (make-shepherd-timedated control #:sysconfdir directory))
(define config
  (scheme-file
   "time-check-shepherd.scm"
   #~(begin
       (use-modules (shepherd service))
       (register-services
        (list (service '(chronyd)
                       #:start (make-forkexec-constructor
                                (list #$(file-append coreutils "/bin/sleep") "1000"))
                       #:stop (make-kill-destructor)))))))

(computed-file
 "mobile-time-check"
 #~(begin
     (mkdir #$output)
     ;; Parse the actual service configuration without starting a time daemon
     ;; or changing the builder's clock.
     (unless (zero? (system* #$(file-append chrony "/sbin/chronyd") "-p" "-f"
                            #$(@@ (spartan services time) %chrony-config)))
       (error "Chrony rejected the mobile time configuration"))
     (setenv "GUIX_PYTHONPATH"
             (string-join
              (list #$(file-append python-dbus
                                  (string-append "/lib/python" (version-major+minor (package-version python))
                                                 "/site-packages"))
                    #$(file-append python-pygobject
                                   (string-append "/lib/python" (version-major+minor (package-version python))
                                                  "/site-packages"))) ":"))
     (setenv "GI_TYPELIB_PATH" #$(file-append glib "/lib/girepository-1.0"))
     (unless (zero? (system* #$(file-append dbus "/bin/dbus-run-session")
                            (string-append "--dbus-daemon=" #$(file-append dbus "/bin/dbus-daemon")) "--"
                            #$(file-append python "/bin/python3")
                            #$(local-file "mobile-time-check.py")
                            #$(file-append shepherd "/bin/shepherd") #$config
                            #$(file-append daemon "/libexec/openrc-settingsd")
                             #$control #$directory))
       (error "Mobile time integration failed"))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "Shepherd timedate1 and NTP control passed.\n" port)))))
