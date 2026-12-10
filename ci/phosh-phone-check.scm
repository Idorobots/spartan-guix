;; Native Wayland/D-Bus integration check; no PinePhone hardware or private PIN.
(use-modules (gnu packages base) (gnu packages glib)
             (guix gexp) (guix modules)
             (spartan packages phosh))

(define controller
  (program-file
   "phosh-phone-check-controller"
   #~(begin
       (use-modules (ice-9 popen) (ice-9 textual-ports) (ice-9 regex))
       (define (spawn command . args)
         (let ((pid (primitive-fork)))
           (when (zero? pid) (apply execl command command args))
           pid))
       (define (query . args)
         (let* ((port (apply open-pipe* OPEN_READ
                             (string-append #$glib:bin "/bin/gdbus")
                             "call" "--session" args))
                (text (get-string-all port))
                (status (close-pipe port)))
           (and (zero? status) text)))
       (define (wait-for name test)
         (let loop ((remaining 100))
           (unless (test)
             (when (zero? remaining) (error "Timed out" name))
             (usleep 100000)
             (loop (- remaining 1)))))
       (define (osk-visible? expected)
         (let ((text (query "--dest" "sm.puri.OSK0" "--object-path" "/sm/puri/OSK0"
                            "--method" "org.freedesktop.DBus.Properties.Get"
                            "sm.puri.OSK0" "Visible")))
           (and text (string-contains text (if expected "true" "false")))))
       (define shell #f)
       (define osk #f)
       (dynamic-wind
         (const #t)
         (lambda ()
           (set! shell (spawn #$(file-append phosh-locked "/libexec/phosh") "--locked"))
           (wait-for "locked Phosh"
                     (lambda ()
                       (let ((text (query "--dest" "org.gnome.ScreenSaver"
                                          "--object-path" "/org/gnome/ScreenSaver"
                                          "--method" "org.gnome.ScreenSaver.GetActiveTime")))
                         ;; GetActive reports display blanking, not locking.
                         ;; GetActiveTime measures time since the screen lock.
                         (and text (string-match "uint32 [1-9]" text)))))
           (set! osk (spawn #$(file-append phosh-osk-stevia "/bin/phosh-osk-stevia")))
           (wait-for "initially hidden OSK" (lambda () (osk-visible? #f)))
           (unless (zero? (system* #$(file-append phosh-keyboard-launcher
                                                    "/bin/phosh-show-keyboard")))
             (error "Manual Keyboard launcher failed"))
           (wait-for "manually visible OSK" (lambda () (osk-visible? #t)))
           (unless (query "--dest" "sm.puri.OSK0" "--object-path" "/sm/puri/OSK0"
                          "--method" "sm.puri.OSK0.SetVisible" "false")
             (error "Could not hide the OSK"))
           (wait-for "hidden OSK" (lambda () (osk-visible? #f))))
         (lambda ()
           (for-each (lambda (pid)
                       (when pid
                         (false-if-exception (kill pid SIGTERM))
                         (waitpid pid)))
                     (list osk shell)))))))

(computed-file
 "phosh-phone-check"
 #~(begin
     (use-modules (ice-9 textual-ports))
     (mkdir #$output)
     (mkdir "home")
     (mkdir "runtime" #o700)
     (mkdir "config")
     (mkdir "config/glib-2.0")
     (mkdir "config/glib-2.0/settings")
     (call-with-output-file "config/glib-2.0/settings/keyfile"
       (lambda (port)
         (display "[org/gnome/desktop/a11y/applications]\nscreen-keyboard-enabled=true\n"
                  port)))
     (setenv "HOME" (string-append (getcwd) "/home"))
     (setenv "XDG_CONFIG_HOME" (string-append (getcwd) "/config"))
     (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/runtime"))
     (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
     (setenv "XDG_SESSION_TYPE" "wayland")
     (setenv "GSETTINGS_BACKEND" "keyfile")
     (setenv "PULSE_CLIENTCONFIG" #$(plain-file "pulse-client.conf" "autospawn=no\n"))
     (setenv "XKB_DEFAULT_MODEL" "ppkb")
     (setenv "WLR_BACKENDS" "headless")
     (setenv "WLR_RENDERER" "pixman")
     (setenv "WLR_HEADLESS_OUTPUTS" "1")
     (setenv "PATH" (string-append #$(file-append dbus "/bin") ":"
                                  #$(file-append coreutils "/bin")))
     (let ((entry (call-with-input-file
                      #$(file-append phosh-locked "/share/applications/mobi.phosh.Shell.desktop")
                    get-string-all)))
       (unless (string-contains entry "/libexec/phosh --locked\n")
         (error "Session entry does not force locked startup")))
     (let ((status
            (with-output-to-file (string-append #$output "/session.log")
              (lambda ()
                (parameterize ((current-error-port (current-output-port)))
                  (system* #$(file-append coreutils "/bin/timeout") "--kill-after=3" "45"
                           #$(file-append dbus "/bin/dbus-run-session") "--"
                           #$(file-append phoc "/bin/phoc") "-v" "-E" #$controller))))))
       (unless (zero? status)
         (display (call-with-input-file (string-append #$output "/session.log") get-string-all))
         (error "Locked shell and manual keyboard integration failed" status)))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "Locked startup and manual OSK checks passed.\n" port)))))
