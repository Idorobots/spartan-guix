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
  #:use-module (gnu system pam)
  #:use-module (gnu system shadow)
  #:use-module ((gnu packages admin) #:select (shepherd-for-home))
  #:use-module (gnu packages bash)
  #:use-module (gnu packages base)
  #:use-module (gnu packages fonts)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages gnome)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages linux)
  #:use-module ((gnu packages telephony) #:select (libcallaudio))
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

(define* (phosh-audio-shepherd-configuration #:optional (call-audio? #f))
  ;; A private user Shepherd owns these processes, including failure recovery
  ;; and ordered shutdown.  GNOME's unregistered autostart apps survive logout.
  (let* ((names (append '(pipewire wireplumber pipewire-pulse)
                        (if call-audio? '(callaudiod) '())))
         (files (map shepherd-service-file
                     (append
                      (list (audio-service 'pipewire pipewire '())
                            (audio-service 'wireplumber wireplumber '(pipewire))
                            (audio-service 'pipewire-pulse pipewire '(pipewire)))
                      (if call-audio?
                          (list (audio-service 'callaudiod libcallaudio
                                               '(pipewire-pulse wireplumber)))
                          '())))))
    (scheme-file
     "phosh-audio.scm"
     #~(begin
         (use-modules (shepherd service))
         (register-services (list #$@(map (lambda (file) #~(load #$file)) files)))
         (for-each (lambda (name)
                     (unless (start-service (lookup-service name))
                       (error "Could not start Phosh audio" name)))
                   '#$names)
         (call-with-output-file
             (string-append (getenv "XDG_RUNTIME_DIR") "/phosh-audio/ready")
           (lambda (port) (display "ready\n" port)))))))

;; Retain the plain audio configuration used by existing checks and hosts.
(define %phosh-audio-shepherd-configuration (phosh-audio-shepherd-configuration))

(define %phosh-audio-configuration
  (file-union
   "phosh-audio-configuration"
   `(("autostart/pulseaudio.desktop"
      ,(plain-file "pulseaudio.desktop"
                   "[Desktop Entry]\nType=Application\nName=PulseAudio\nHidden=true\n"))
      ("pulse/client.conf" ,(plain-file "client.conf" "autospawn = no\n")))))

(define %phosh-session-configuration
  ;; Phoc deliberately has no Xwayland.  This X11-only autostart otherwise
  ;; exits repeatedly and produces misleading session-component failures.
  (file-union
   "phosh-session-configuration"
   `(("autostart/org.gnome.SettingsDaemon.XSettings.desktop"
      ,(plain-file "org.gnome.SettingsDaemon.XSettings.desktop"
                   "[Desktop Entry]\nType=Application\nName=XSettings\nHidden=true\n")))))

(define %phosh-osk-autostart
  ;; Start at the upstream Panel phase, and let GNOME Session track Stevia's
  ;; RegisterClient handshake and restart it if it exits unexpectedly.
  (mixed-text-file
   "sm.puri.OSK0.desktop"
   "[Desktop Entry]\nType=Application\nName=On-screen keyboard\nExec="
   phosh-osk-stevia "/bin/phosh-osk-stevia --allow-replacement\n"
   "OnlyShowIn=Phosh;\nNoDisplay=true\nX-GNOME-Autostart-Phase=Panel\n"
   "X-GNOME-Provides=inputmethod\nX-GNOME-Autostart-Notify=true\nX-GNOME-AutoRestart=true\n"))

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

(define* (session-with-audio package #:optional (call-audio? #f))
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
                    "--config" #$(if call-audio?
                                     (phosh-audio-shepherd-configuration #t)
                                     %phosh-audio-shepherd-configuration)))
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
                  (format (current-error-port) "Phosh session exited with wait status ~s~%" status)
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

(define* (phosh-session #:key (package phosh) (keyboard-model "ppkb") dconf-profile
                       (call-audio? #f))
  (program-file
   "phosh-session-launcher"
   #~(begin
       (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
       (setenv "XDG_SESSION_TYPE" "wayland")
       (setenv "XKB_DEFAULT_MODEL" #$keyboard-model)
       (setenv "MOZ_ENABLE_WAYLAND" "1")
       #$@(if dconf-profile (list #~(setenv "DCONF_PROFILE" #$dconf-profile)) '())
       ;; The package/session manager selects GPU rendering and a session bus.
       ;; Source the Guix profile for session discovery and GSettings schemas.
       (execl #$(file-append bash "/bin/bash") "bash" "--login" "-c"
               (string-append
                ;; greetd attaches session output to the VT, not its daemon
                ;; log.  Keep the failed session across automatic relogin.
                "umask 077\n"
                "state=${XDG_STATE_HOME:-$HOME/.local/state}/phosh\n"
                #$(file-append coreutils "/bin/mkdir") " -p \"$state\"\n"
                "if test -f \"$state/session.log\"; then "
                #$(file-append coreutils "/bin/mv")
                " -f \"$state/session.log\" \"$state/session.log.previous\"; fi\n"
                "exec >>\"$state/session.log\" 2>&1\n"
                ;; Set these after the login profile, which may set XDG paths.
                "export XDG_CONFIG_DIRS=" #$%phosh-session-configuration
                ":" #$%phosh-audio-configuration
                ;; /etc/profile sets XDG_CONFIG_DIRS to profile directories,
                ;; omitting /etc/xdg where our OSK autostart entry is installed.
                ":/etc/xdg\"${XDG_CONFIG_DIRS:+:}$XDG_CONFIG_DIRS\"\n"
                "export PULSE_CLIENTCONFIG="
                #$(file-append %phosh-audio-configuration "/pulse/client.conf") "\n"
                "exec " #$(session-with-audio package call-audio?))))))

(define* (with-phosh os #:key (autologin-user #f) (keyboard-model "ppkb")
                     (locked? #f) (on-screen-keyboard? #f) (call-audio? #f)
                     dconf-profile)
  "Add a Phosh session on VT7 to OS.  Existing networking and modem services
are retained.  AUTOLOGIN-USER must name an account declared by the host.
LOCKED? starts the shell locked, including after logout when AUTOLOGIN-USER is
set.  ON-SCREEN-KEYBOARD? starts Stevia for the shell's stock manual controls."
  (when (and autologin-user
             (not (any (lambda (user) (string=? autologin-user (user-account-name user)))
                       (operating-system-users os))))
    (error "Phosh autologin user must be declared by the host" autologin-user))
  (let* ((shell (if locked? phosh-locked phosh))
         (session
          (greetd-user-session
            (command (phosh-session #:package shell #:keyboard-model keyboard-model
                                    #:dconf-profile dconf-profile #:call-audio? call-audio?))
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
                          (default-session-user
                            (if (and locked? autologin-user) autologin-user "greeter"))
                          (default-session-command
                            (if (and locked? autologin-user)
                                session
                                (greetd-agreety-session (command session))))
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
        (simple-service 'phosh-pam pam-root-service-type
                        (list (unix-pam-service "phosh" #:allow-empty-passwords? #f)))
        (simple-service 'phosh-runtime profile-service-type
                        (append
                         (list shell feedbackd-next gnome-settings-daemon
                               gsettings-desktop-schemas adwaita-icon-theme
                               font-dejavu mesa pipewire wireplumber)
                         (if on-screen-keyboard?
                              (list phosh-osk-stevia) '())
                         (if call-audio? (list libcallaudio) '())))
        (simple-service
         'phosh-session-autostart etc-service-type
         (if on-screen-keyboard?
             `(("xdg/autostart/sm.puri.OSK0.desktop" ,%phosh-osk-autostart))
             '()))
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
