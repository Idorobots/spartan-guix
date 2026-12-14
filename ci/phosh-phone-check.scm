;; Locked startup integration check; no PinePhone hardware or private PIN.
(use-modules (gnu packages base) (gnu packages glib)
             (guix gexp) (guix modules)
             (spartan packages phosh))

(define controller
  (program-file
   "phosh-phone-check-controller"
   #~(begin
       (use-modules (ice-9 popen) (ice-9 textual-ports) (ice-9 regex))
       (let ((shell (primitive-fork)))
         (when (zero? shell)
           (execl #$(file-append phosh-locked "/libexec/phosh") "phosh" "--locked"))
         (dynamic-wind
           (const #t)
           (lambda ()
             (let wait ((remaining 100))
               (let* ((port (open-pipe* OPEN_READ
                                       (string-append #$glib:bin "/bin/gdbus")
                                       "call" "--session" "--dest" "org.gnome.ScreenSaver"
                                       "--object-path" "/org/gnome/ScreenSaver"
                                       "--method" "org.gnome.ScreenSaver.GetActiveTime"))
                      (text (get-string-all port))
                      (status (close-pipe port)))
                 (unless (and (zero? status) (string-match "uint32 [1-9]" text))
                   (when (zero? remaining) (error "Timed out waiting for locked Phosh"))
                   (usleep 100000)
                   (wait (- remaining 1))))))
           (lambda ()
             (false-if-exception (kill shell SIGTERM))
             (waitpid shell)))))))

(computed-file
 "phosh-phone-check"
 #~(begin
     (use-modules (ice-9 textual-ports))
     (mkdir #$output)
     (mkdir "home")
     (mkdir "runtime" #o700)
     (setenv "HOME" (string-append (getcwd) "/home"))
     (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/runtime"))
     (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
     (setenv "XDG_SESSION_TYPE" "wayland")
     (setenv "GSETTINGS_BACKEND" "memory")
     (setenv "PULSE_CLIENTCONFIG" #$(plain-file "pulse-client.conf" "autospawn=no\n"))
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
                  (system* #$(file-append coreutils "/bin/timeout") "--kill-after=3" "30"
                           #$(file-append dbus "/bin/dbus-run-session") "--"
                           #$(file-append phoc "/bin/phoc") "-v" "-E" #$controller))))))
       (unless (zero? status)
         (display (call-with-input-file (string-append #$output "/session.log") get-string-all))
         (error "Locked shell integration failed" status)))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "Locked startup check passed.\n" port)))))
