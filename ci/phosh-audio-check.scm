;; Exercise the actual session supervisor, PulseAudio protocol and ALSA plugin
;; without a physical sound card.  The minimal GNOME session isolates audio
;; lifecycle from settings daemons that require a running phone/logind instance.
(use-modules (gnu packages base)
             (gnu packages glib)
             (gnu packages linux)
             (gnu packages pulseaudio)
             (gnu packages telephony)
             (gnu services sound)
             (guix gexp)
             (spartan packages phosh)
             (spartan services phosh))

(define alsa-config
  (mixed-text-file
   "phosh-audio-test-asound.conf"
   "<" (file-append alsa-lib "/share/alsa/alsa.conf") ">\n<"
   ((@@ (gnu services sound) alsa-config-file)
    (alsa-configuration
      (options (@@ (spartan services phosh) %phosh-alsa-options)))) ">\n"))

(define session-config
  (file-union
   "phosh-audio-test-session"
   `(("gnome-session/sessions/phosh-audio-check.session"
      ,(plain-file "phosh-audio-check.session"
                   "[GNOME Session]\nName=Phosh audio check\nRequiredComponents=\n")))))

(define check
  (program-file
   "phosh-audio-check"
   #~(begin
       (use-modules (ice-9 popen) (ice-9 textual-ports))
       (define (run . command)
         (unless (zero? (apply system* command)) (error "Audio command failed" command)))
       (define (pulse-info)
         (let* ((port (open-pipe* OPEN_READ #$(file-append pulseaudio "/bin/pactl") "info"))
                (text (get-string-all port))
                (status (close-pipe port)))
           (and (zero? status) (string-contains text "PipeWire"))))
        (unless (member "/etc/xdg" (string-split (getenv "XDG_CONFIG_DIRS") #\:))
          (error "Session launcher omitted system autostarts from XDG_CONFIG_DIRS"))
        (define manager (primitive-fork))
       (when (zero? manager)
         (execl #$(file-append phosh-session-manager "/libexec/gnome-session-binary")
                "gnome-session-binary" "--session=phosh-audio-check"))
       (dynamic-wind
         (const #t)
         (lambda ()
           (let wait ((remaining 20))
             (unless (pulse-info)
               (when (zero? remaining) (error "PipeWire PulseAudio server did not start"))
               (sleep 1)
               (wait (- remaining 1))))
            (run #$(file-append pipewire "/bin/pw-cli") "info" "0")
            (when (equal? "1" (getenv "PHOSH_CHECK_CALL_AUDIO"))
              (let wait ((remaining 20))
                (let* ((port (open-pipe* OPEN_READ (string-append #$glib:bin "/bin/gdbus")
                                         "call" "--session" "--dest" "org.freedesktop.DBus"
                                         "--object-path" "/org/freedesktop/DBus"
                                         "--method" "org.freedesktop.DBus.NameHasOwner"
                                         "org.mobian_project.CallAudio"))
                       (text (get-string-all port))
                       (status (close-pipe port)))
                  (unless (and (zero? status) (string-contains text "true"))
                    (when (zero? remaining) (error "Supervised callaudiod did not start"))
                    (sleep 1)
                    (wait (- remaining 1)))))
              (run #$(file-append libcallaudio "/bin/callaudiocli") "--status"))
           (let* ((port (open-pipe* OPEN_READ #$(file-append wireplumber "/bin/wpctl") "status"))
                  (text (get-string-all port))
                  (status (close-pipe port)))
             (display text)
             (unless (and (zero? status) (string-contains text "WirePlumber"))
               (error "WirePlumber is not connected to the audio graph")))
           (run #$(file-append pulseaudio "/bin/pactl") "load-module" "module-null-sink"
                "sink_name=phosh_audio_check")
           (run #$(file-append pulseaudio "/bin/pactl") "set-default-sink" "phosh_audio_check")
           ;; A default-device ALSA application must reach PipeWire, not hardware.
           (run #$(file-append alsa-utils "/bin/aplay") "-D" "default" "-t" "raw"
                "-f" "S16_LE" "-c" "2" "-r" "48000" "-d" "1" "/dev/zero")
           (run (string-append #$glib:bin "/bin/gdbus") "call" "--session"
                "--dest" "org.gnome.SessionManager" "--object-path" "/org/gnome/SessionManager"
                "--method" "org.gnome.SessionManager.Logout" "2")
           (let ((status (cdr (waitpid manager))))
             (set! manager #f)
             (unless (equal? 0 (status:exit-val status))
               (error "Audio session failed to shut down" status))))
         (lambda ()
           (when manager
             (false-if-exception (kill manager SIGTERM))
             (waitpid manager)))))))

(define launcher
  (phosh-session
   #:package (file-union "phosh-audio-test-launcher" `(("bin/phosh-session" ,check)))))

(define phone-launcher
  (phosh-session
   #:package (file-union "phosh-audio-test-launcher" `(("bin/phosh-session" ,check)))
   #:call-audio? #t))

(computed-file
 "phosh-audio-check"
 #~(begin
     (mkdir #$output)
     (mkdir "home")
     (mkdir "runtime")
     (chmod "runtime" #o700)
     (setenv "HOME" (string-append (getcwd) "/home"))
     (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/runtime"))
     (setenv "XDG_CONFIG_DIRS" #$session-config)
     (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
     (setenv "XDG_SESSION_TYPE" "wayland")
     (setenv "GSETTINGS_BACKEND" "memory")
     (setenv "ALSA_CONFIG_PATH" #$alsa-config)
     (setenv "WLR_BACKENDS" "headless")
     (setenv "WLR_RENDERER" "pixman")
     (setenv "WLR_HEADLESS_OUTPUTS" "1")
     (setenv "PATH" (string-append #$(file-append dbus "/bin") ":"
                                  #$(file-append coreutils "/bin")))
      ;; Re-login must work in the same runtime directory, with no stale socket
      ;; or readiness marker mistaken for an already-running supervisor.
      (for-each
        (lambda (login)
          (setenv "PHOSH_CHECK_CALL_AUDIO" (if (eq? login 'second) "1" "0"))
         (unsetenv "PULSE_CLIENTCONFIG")
         (unless (zero? (apply system* #$(file-append coreutils "/bin/timeout")
                              "--kill-after=3" "60"
                              (append
                               ;; Also exercise the launcher's own bus creation.
                               (if (eq? login 'first)
                                   (list #$(file-append dbus "/bin/dbus-run-session") "--")
                                   '())
                                (list #$(file-append phoc "/bin/phoc") "-E"
                                      (if (eq? login 'second) #$phone-launcher #$launcher)))))
           (error "Phosh audio session check failed" login))
         (setenv "PULSE_CLIENTCONFIG"
                 #$(file-append (@@ (spartan services phosh) %phosh-audio-configuration)
                                "/pulse/client.conf"))
         (when (or (zero? (system* #$(file-append pulseaudio "/bin/pactl") "info"))
                   (zero? (system* #$(file-append pipewire "/bin/pw-cli") "info" "0")))
           (error "Audio server survived session logout" login)))
       '(first second))
     (call-with-output-file (string-append #$output "/result")
        (lambda (port) (display "Phosh PipeWire/callaudiod startup, ALSA playback and logout passed.\n" port)))))
