;;; Session composition adapted from shegeley/x-files,
;;; src/x-files/services/phosh.scm at b0817cbd3cba5b5ed4e1bb75e3d448f8e364453c.
;;; https://github.com/shegeley/x-files (GPL-3.0).
;;; Changes: use Guix greetd, preserve existing services, enable hardware
;;; rendering, and keep accounts/autologin under the host configuration.
;;; SPDX-License-Identifier: GPL-3.0-only

(define-module (spartan services phosh)
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services dbus)
  #:use-module (gnu services desktop)
  #:use-module (gnu services networking)
  #:use-module (gnu services shepherd)
  #:use-module (gnu services sound)
  #:use-module (gnu system)
  #:use-module ((gnu packages admin) #:select (shepherd-for-home))
  #:use-module (gnu packages bash)
  #:use-module (gnu packages fonts)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages gnome)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages linux)
  #:use-module (guix gexp)
  #:use-module (spartan packages mobile-broadband)
  #:use-module (spartan packages phosh)
  #:use-module (srfi srfi-1)
  #:export (phosh-session with-phosh))

(define (audio-service name package requirements)
  (shepherd-service
    (provision (list name))
    (requirement requirements)
    (documentation (string-append "Phosh session audio: " (symbol->string name)))
    (start #~(make-forkexec-constructor
              (list #$(file-append package (string-append "/bin/" (symbol->string name))))))
    (stop #~(make-kill-destructor))))

(define %phosh-audio-shepherd-configuration
  ;; A private user Shepherd owns these processes, including failure recovery
  ;; and ordered shutdown.  GNOME's unregistered autostart apps survive logout.
  (let ((files (map shepherd-service-file
                    (list (audio-service 'pipewire pipewire '())
                          (audio-service 'wireplumber wireplumber '(pipewire))
                          (audio-service 'pipewire-pulse pipewire '(pipewire))))))
    (scheme-file
     "phosh-audio.scm"
     #~(begin
         (use-modules (shepherd service))
         (register-services (list #$@(map (lambda (file) #~(load #$file)) files)))
         (for-each (lambda (name)
                     (unless (start-service (lookup-service name))
                       (error "Could not start Phosh audio" name)))
                   '(pipewire wireplumber pipewire-pulse))
         (call-with-output-file
             (string-append (getenv "XDG_RUNTIME_DIR") "/phosh-audio/ready")
           (lambda (port) (display "ready\n" port)))))))

(define %phosh-audio-configuration
  (file-union
   "phosh-audio-configuration"
   `(("autostart/pulseaudio.desktop"
      ,(plain-file "pulseaudio.desktop"
                   "[Desktop Entry]\nType=Application\nName=PulseAudio\nHidden=true\n"))
     ("pulse/client.conf" ,(plain-file "client.conf" "autospawn = no\n")))))

(define %phosh-alsa-options
  ;; As in Guix Home's PipeWire service, resolve the ALSA plugins explicitly:
  ;; alsa-lib's compiled-in plugin directory belongs to another store item.
  (list #~(string-append
           "<" #$pipewire "/share/alsa/alsa.conf.d/50-pipewire.conf>\n"
           "<" #$pipewire "/share/alsa/alsa.conf.d/99-pipewire-default.conf>\n"
           "pcm_type.pipewire { lib \"" #$pipewire
           "/lib/alsa-lib/libasound_module_pcm_pipewire.so\" }\n"
           "ctl_type.pipewire { lib \"" #$pipewire
           "/lib/alsa-lib/libasound_module_ctl_pipewire.so\" }\n")))

(define (session-with-audio package)
  (program-file
   "phosh-session-with-audio"
   #~(begin
       ;; Phosh normally creates its own bus.  Create it first when needed so
       ;; WirePlumber and the shell share the same session bus from startup.
       (unless (getenv "DBUS_SESSION_BUS_ADDRESS")
         (execl #$(file-append dbus "/bin/dbus-run-session") "dbus-run-session"
                "--" (car (command-line))))
       (let* ((runtime (or (getenv "XDG_RUNTIME_DIR")
                           (error "Phosh audio requires an elogind runtime directory")))
              (directory (string-append runtime "/phosh-audio"))
              (socket (string-append directory "/socket"))
              (ready (string-append directory "/ready")))
         (unless (file-exists? directory) (mkdir directory #o700))
         (when (file-exists? socket) (error "Another Phosh audio session is running"))
         (when (file-exists? ready) (delete-file ready))
         (let ((pid (primitive-fork)))
           (when (zero? pid)
             (execl #$(file-append shepherd-for-home "/bin/shepherd") "shepherd"
                    "--socket" socket "--logfile" (string-append directory "/shepherd.log")
                    (string-append "--pid=" directory "/pid")
                    "--config" #$%phosh-audio-shepherd-configuration))
           (exit
            (dynamic-wind
              (const #t)
              (lambda ()
                (let wait ((remaining 100))
                  (unless (file-exists? ready)
                    (unless (zero? (car (waitpid pid WNOHANG)))
                      (set! pid #f)
                      (error "Phosh audio supervisor exited; see its shepherd.log"))
                    (when (zero? remaining) (error "Phosh audio startup timed out"))
                    (usleep 100000)
                    (wait (- remaining 1))))
                (let ((status (system* #$(file-append package "/bin/phosh-session"))))
                  (or (status:exit-val status) 1)))
              (lambda ()
                (when pid
                  (false-if-exception (kill pid SIGTERM))
                  (waitpid pid))
                ;; Shepherd leaves its explicitly named socket behind.  Only
                ;; remove our files after the supervisor has been reaped.
                (for-each (lambda (file)
                            (when (file-exists? file) (delete-file file)))
                          (list socket ready (string-append directory "/pid")))))))))))

(define* (phosh-session #:key (package phosh) (keyboard-model "ppkb"))
  (program-file
   "phosh-session-launcher"
   #~(begin
       (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
       (setenv "XDG_SESSION_TYPE" "wayland")
       (setenv "XKB_DEFAULT_MODEL" #$keyboard-model)
       ;; The package/session manager selects GPU rendering and a session bus.
       ;; Source the Guix profile for session discovery and GSettings schemas.
       (execl #$(file-append bash "/bin/bash") "bash" "--login" "-c"
              (string-append
               ;; Set these after the login profile, which may set XDG paths.
               "export XDG_CONFIG_DIRS=" #$%phosh-audio-configuration
               ":\"${XDG_CONFIG_DIRS:-/etc/xdg}\"\n"
               "export PULSE_CLIENTCONFIG="
               #$(file-append %phosh-audio-configuration "/pulse/client.conf") "\n"
               "exec " #$(session-with-audio package))))))

(define* (with-phosh os #:key (autologin-user #f) (keyboard-model "ppkb"))
  "Add a Phosh session on VT7 to OS.  Existing networking and modem services
are retained.  AUTOLOGIN-USER must name an account declared by the host."
  (let* ((session
          (greetd-user-session
            (command (phosh-session #:keyboard-model keyboard-model))
            (command-args '())
            (xdg-session-type "wayland")))
         (additions
          (list
           (service dbus-root-service-type)
           (service polkit-service-type)
           (service elogind-service-type)
           (service wpa-supplicant-service-type)
           (service network-manager-service-type)
           (service modem-manager-service-type)
           (service upower-service-type)
           (service alsa-service-type)
           (service rtkit-service-type)
           (service greetd-service-type
                    (greetd-configuration
                      (allow-empty-passwords? #f)
                      (terminals
                       (list
                        (greetd-terminal-configuration
                          (terminal-vt "7")
                          (terminal-switch #t)
                          (extra-shepherd-requirement '(elogind dbus-system))
                          (default-session-command (greetd-agreety-session (command session)))
                          (initial-session-user autologin-user)
                          (initial-session-command session))))))))
         (combined-services
          (fold (lambda (item services)
                  (if (any (lambda (existing)
                             (eq? (service-kind item) (service-kind existing))) services)
                      services
                      (cons item services)))
                ;; Migrate the old PulseAudio setup too: its ALSA extension
                ;; would otherwise redirect applications to the old plugin.
                (remove (lambda (s) (eq? (service-kind s) pulseaudio-service-type))
                        (operating-system-user-services os))
                additions)))
    (when (any (lambda (s) (eq? (service-kind s) dhcpcd-service-type)) combined-services)
      (error "Phosh uses NetworkManager; remove the competing dhcpcd service"))
    (when (any (lambda (s) (eq? (service-kind s) greetd-service-type))
               (operating-system-user-services os))
      (error "with-phosh requires VT7's greetd service to be configured here"))
    (operating-system
      (inherit os)
      (services
       (cons*
        (simple-service 'phosh-runtime profile-service-type
                        (list phosh feedbackd-next gnome-settings-daemon
                              gsettings-desktop-schemas adwaita-icon-theme
                              font-dejavu mesa pipewire wireplumber))
        (simple-service 'phosh-udev udev-service-type (list feedbackd-next))
        (modify-services combined-services
          (alsa-service-type config =>
            (alsa-configuration
              (inherit config)
              (default-pcm #f)
              (default-ctl #f)
              (options (append (alsa-configuration-options config)
                               %phosh-alsa-options))))
          (polkit-service-type config =>
            (polkit-configuration (inherit config) (polkit polkit-next)))
          (modem-manager-service-type config =>
            (modem-manager-configuration (inherit config) (modem-manager modem-manager-next)))))))))
