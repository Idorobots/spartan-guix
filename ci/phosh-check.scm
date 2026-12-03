;; Native headless smoke test for the packaged shell.  It exercises runtime
;; schemas, linkage and Wayland startup; it does not emulate PinePhone hardware.
(use-modules (gnu packages base) (gnu packages glib)
             (guix gexp) (spartan packages phosh))

(computed-file
 "phosh-headless-check"
 #~(begin
     (use-modules (ice-9 textual-ports))
     (define (run . command)
       (unless (zero? (apply system* command)) (error "Phosh runtime check failed" command)))
     (mkdir #$output)
     (mkdir "home")
     (mkdir "runtime")
     (chmod "runtime" #o700)
     (setenv "HOME" (string-append (getcwd) "/home"))
     (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/runtime"))
     (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
     (setenv "XDG_SESSION_TYPE" "wayland")
     (setenv "GSETTINGS_BACKEND" "memory")
     (setenv "XKB_DEFAULT_MODEL" "ppkb")
     (setenv "WLR_BACKENDS" "headless")
     (setenv "WLR_RENDERER" "pixman")
     (setenv "WLR_HEADLESS_OUTPUTS" "1")
     (setenv "PATH" (string-append #$(file-append dbus "/bin") ":"
                                  #$(file-append coreutils "/bin")))
     (run #$(file-append phosh "/libexec/phosh") "--version")
     (run #$(file-append phosh "/bin/phosh-session") "--version")
     (run #$(file-append dbus "/bin/dbus-run-session") "--"
          #$(file-append phosh-session-manager "/libexec/gnome-session-binary") "--help")
     (let* ((log (string-append #$output "/session.log"))
            (status
             (with-output-to-file log
               (lambda ()
                 (parameterize ((current-error-port (current-output-port)))
                   (system* #$(file-append coreutils "/bin/timeout") "--kill-after=2" "8"
                            #$(file-append dbus "/bin/dbus-run-session") "--"
                            #$(file-append phoc "/bin/phoc") "-v" "-E"
                            #$(file-append phosh "/libexec/phosh"))))))
            (text (call-with-input-file log get-string-all)))
       (display text)
       ;; The shell and compositor should remain alive until our timeout.
       (unless (equal? 124 (status:exit-val status))
         (error "Headless Phosh exited before the smoke-test timeout" status))
       (unless (and (string-contains text "Phosh ready")
                    (not (string-contains text "Could not load a pixbuf"))
                    (not (string-contains text "gdk-pixbuf does not provide SVG support")))
         (error "Phosh startup or SVG icon loading failed")))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "Phosh headless startup passed.\n" port)))))
