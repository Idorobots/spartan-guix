;; Exercise the installed activation file and daemon without a modem or host bus.
(use-modules (gnu packages glib) (guix gexp)
             (spartan packages mobile-broadband))

(define client
  (program-file
   "mmsd-check-client"
   #~(begin
       ;; Supply an isolated, empty bus in place of the real system bus.
       ;; Update the activation environment too: the daemon is spawned by D-Bus.
       (setenv "DBUS_SYSTEM_BUS_ADDRESS" (getenv "DBUS_SESSION_BUS_ADDRESS"))
       (unless (zero? (system* #$(file-append dbus "/bin/dbus-update-activation-environment")
                              "DBUS_SYSTEM_BUS_ADDRESS"))
         (error "Could not set the isolated system bus"))
       (execl (string-append #$glib:bin "/bin/gdbus") "gdbus"
              "call" "--session" "--dest" "org.ofono.mms"
              "--object-path" "/org/ofono/mms"
              "--method" "org.ofono.mms.Manager.GetServices"))))

(computed-file
 "mmsd-check"
 #~(begin
     (use-modules (ice-9 popen) (ice-9 textual-ports))
     (setenv "HOME" (getcwd))
     (setenv "XDG_DATA_DIRS" #$(file-append mmsd-tng "/share"))
     (let* ((pipe (open-pipe* OPEN_READ
                              #$(file-append dbus "/bin/dbus-run-session")
                              (string-append "--dbus-daemon="
                                             #$(file-append dbus "/bin/dbus-daemon"))
                              "--" #$client))
            (result (get-string-all pipe))
            (status (close-pipe pipe)))
       (unless (and (zero? status) (string-contains result "[]"))
         (error "MMS session D-Bus activation failed" status result)))
     (mkdir #$output)
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "MMS daemon activated on the session bus.\n" port)))))
