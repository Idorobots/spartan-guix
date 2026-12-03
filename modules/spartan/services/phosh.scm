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
  #:use-module (gnu services sound)
  #:use-module (gnu system)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages fonts)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages gnome)
  #:use-module (gnu packages pulseaudio)
  #:use-module (guix gexp)
  #:use-module (spartan packages mobile-broadband)
  #:use-module (spartan packages phosh)
  #:use-module (srfi srfi-1)
  #:export (phosh-session with-phosh))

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
              (string-append "exec " #$(file-append package "/bin/phosh-session"))))))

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
           (service pulseaudio-service-type)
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
                (operating-system-user-services os) additions)))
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
                              font-dejavu mesa pulseaudio))
        (simple-service 'phosh-udev udev-service-type (list feedbackd-next))
        (modify-services combined-services
          (polkit-service-type config =>
            (polkit-configuration (inherit config) (polkit polkit-next)))
          (modem-manager-service-type config =>
            (modem-manager-configuration (inherit config) (modem-manager modem-manager-next)))))))))
