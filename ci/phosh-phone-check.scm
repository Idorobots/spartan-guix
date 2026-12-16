;; Locked startup integration check; no PinePhone hardware or private PIN.
(use-modules (gnu packages base) (gnu packages glib)
              (gnu services dbus)
              (guix gexp) (guix modules)
              (spartan packages phosh) (spartan services phosh)
              ((spartan packages phone-apps) #:select (geoclue-mobile)))

(define location-runtime
  (wrapped-dbus-service
   geoclue-mobile "libexec/geoclue"
   `(("GEOCLUE_CONFIG_FILE"
      ,(plain-file "geoclue-check.conf"
                   ;; Construct the web source and its libsoup/GIO proxy
                   ;; resolver too. With every source disabled, the missing
                   ;; proxy schemas in the system-service environment went
                   ;; undetected. Never contact an external location service.
                   "[agent]\nwhitelist=sm.puri.Phosh\n[wifi]\nenable=true\nurl=http://127.0.0.1:9/geolocate\nsubmit-data=false\n[3g]\nenable=false\n[cdma]\nenable=false\n[modem-gps]\nenable=false\n[network-nmea]\nenable=false\n[compass]\nenable=false\n[static-source]\nenable=false\n")))))

(define location-bus-config
  ;; Only the retained GeoClue policy allows calls to the daemon here. A
  ;; permissive dbus-run-session alone would hide the missing policy directory.
  (mixed-text-file
   "geoclue-check-bus.conf"
   "<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen>\n"
   "<policy context=\"default\"><allow user=\"*\"/>"
   "<allow own=\"org.freedesktop.GeoClue2\"/>"
   "<deny send_type=\"method_call\"/><allow send_destination=\"org.freedesktop.DBus\"/>"
   "<allow send_type=\"method_return\"/><allow send_type=\"error\"/>"
   "<allow receive_sender=\"*\"/></policy>\n"
   "<includedir>" location-runtime "/etc/dbus-1/system.d</includedir></busconfig>\n"))

(define location-controller
  (program-file
   "phosh-location-controller"
   #~(begin
       (setenv "DBUS_SYSTEM_BUS_ADDRESS" (getenv "DBUS_SESSION_BUS_ADDRESS"))
       ;; System-bus activation has no login profile. The package wrapper must
       ;; supply both its GIO modules and the schemas they require.
       (unsetenv "GSETTINGS_SCHEMA_DIR")
       (unsetenv "GIO_EXTRA_MODULES")
       (unsetenv "GIO_USE_PROXY_RESOLVER")
       (setenv "XDG_DATA_DIRS" "/no-profile-schemas")
       ;; Execute the generated Guix wrapper, not the daemon directly.
       (use-modules (ice-9 popen) (ice-9 textual-ports) (ice-9 regex))
       (let ((geoclue (call-with-input-file
                          #$(file-append geoclue-mobile "/libexec/geoclue")
                        get-string-all)))
         (unless (string-contains geoclue "GIO_EXTRA_MODULES")
           (error "GeoClue wrapper does not expose its GIO TLS module path")))
       (let* ((service (call-with-input-file
                          #$(file-append location-runtime
                                         "/share/dbus-1/system-services/org.freedesktop.GeoClue2.service")
                        get-string-all))
              (exec (match:substring (string-match "Exec=([^\n]+)" service) 1))
              (daemon (primitive-fork)))
         (when (zero? daemon) (execl exec exec))
         (dynamic-wind
           (const #t)
           (lambda ()
             (let wait ((remaining 50))
               (let* ((port (open-pipe* OPEN_READ (string-append #$glib:bin "/bin/gdbus")
                                       "call" "--system" "--timeout=2"
                                       "--dest" "org.freedesktop.GeoClue2"
                                       "--object-path" "/org/freedesktop/GeoClue2/Manager"
                                       "--method" "org.freedesktop.DBus.Properties.GetAll"
                                       "org.freedesktop.GeoClue2.Manager"))
                      (text (get-string-all port))
                      (status (close-pipe port)))
                 (unless (and (zero? status) (string-contains text "AvailableAccuracyLevel"))
                   (when (zero? remaining) (error "GeoClue wrapper/policy rejects client calls"))
                   (usleep 100000)
                   (wait (- remaining 1)))))
             (display "GeoClue wrapper retains bus policy and serves client requests.\n"))
           (lambda ()
             (false-if-exception (kill daemon SIGTERM))
             (waitpid daemon)))))))

(define session-config
  (file-union
   "phosh-phone-test-session"
   `(("gnome-session/sessions/phosh-phone-check.session"
      ,(plain-file "phosh-phone-check.session"
                   "[GNOME Session]\nName=Phosh phone check\nRequiredComponents=mobi.phosh.Shell;sm.puri.OSK0;\n"))
     ("autostart/mobi.phosh.Shell.desktop"
      ,(file-append phosh-locked "/share/applications/mobi.phosh.Shell.desktop"))
     ("autostart/sm.puri.OSK0.desktop"
      ,(@@ (spartan services phosh) %phosh-osk-autostart)))))

(define platform-controller
  (program-file
   "phosh-phone-platform-controller"
   #~(begin
       (use-modules (ice-9 popen) (ice-9 textual-ports))
       ;; An isolated bus stands in for the system bus; no root or host daemon.
       (setenv "DBUS_SYSTEM_BUS_ADDRESS" (getenv "DBUS_SESSION_BUS_ADDRESS"))
       (setenv "XDG_DATA_DIRS" #$(file-append cellbroadcastd "/share"))
       ;; As Mobile Settings does, activate the session service and read its
       ;; modem capability. Without hardware the correct capability is false.
       (let* ((port (open-pipe* OPEN_READ (string-append #$glib:bin "/bin/gdbus")
                               "call" "--session" "--timeout=5"
                               "--dest" "org.freedesktop.cbd"
                               "--object-path" "/org/freedesktop/cbd"
                               "--method" "org.freedesktop.DBus.Properties.Get"
                               "org.freedesktop.cbd" "CbsSupported"))
              (text (get-string-all port))
              (status (close-pipe port)))
         (unless (and (zero? status) (string-contains text "false"))
           (error "Cell broadcast session service failed" text)))
       (setenv "GARDENHOSTD_ETC_MACHINE_INFO" (string-append (getcwd) "/machine-info"))
       (setenv "GARDENHOSTD_ETC_HOSTNAME" (string-append (getcwd) "/hostname"))
       (define (metadata text)
         (call-with-output-file "machine-info" (lambda (port) (display text port))))
       (define (property name expected)
         (let* ((port (open-pipe* OPEN_READ (string-append #$glib:bin "/bin/gdbus")
                                 "call" "--system" "--timeout=2"
                                 "--dest" "org.freedesktop.hostname1"
                                 "--object-path" "/org/freedesktop/hostname1"
                                 "--method" "org.freedesktop.DBus.Properties.Get"
                                 "org.freedesktop.hostname1" name))
                (text (get-string-all port))
                (status (close-pipe port)))
           (and (zero? status) (string-contains text expected))))
       (metadata "CHASSIS=handset\nPRETTY_HOSTNAME=\"PinePhone\"\n")
       (call-with-output-file "hostname" (lambda (port) (display "pinephone\n" port)))
       (let ((daemon (primitive-fork)))
         (when (zero? daemon)
           (execl #$(file-append gardenhostd-with-chassis "/libexec/gardenhostd") "gardenhostd"))
         (dynamic-wind
           (const #t)
           (lambda ()
             (let wait ((remaining 50))
               (unless (property "Chassis" "'handset'")
                 (when (zero? remaining) (error "hostname1 does not report handset chassis"))
                 (usleep 100000)
                 (wait (- remaining 1))))
             (unless (and (property "StaticHostname" "'pinephone'")
                          (property "PrettyHostname" "'PinePhone'"))
               (error "Chassis support broke existing hostname properties"))
             (metadata "CHASSIS=\"tablet\"\n")
             (unless (property "Chassis" "'tablet'")
               (error "hostname1 did not read quoted chassis metadata"))
             (delete-file "machine-info")
             (unless (property "Chassis" "''")
               (error "Missing chassis metadata must return an empty string")))
           (lambda ()
             (false-if-exception (kill daemon SIGTERM))
             (waitpid daemon)))))))

(define controller
  (program-file
   "phosh-phone-check-controller"
   #~(begin
       (use-modules (ice-9 popen) (ice-9 textual-ports) (ice-9 regex))
       (define (check-visible visible)
         (let* ((port (open-pipe* OPEN_READ (string-append #$glib:bin "/bin/gdbus")
                                 "call" "--session" "--dest" "sm.puri.OSK0"
                                 "--object-path" "/sm/puri/OSK0"
                                 "--method" "org.freedesktop.DBus.Properties.Get"
                                 "sm.puri.OSK0" "Visible"))
                (text (get-string-all port))
                (status (close-pipe port)))
           (unless (and (zero? status) (string-contains text visible))
             (error "Unexpected OSK visibility" visible text))))
       (let ((shell (primitive-fork)))
         (when (zero? shell)
            (execl #$(file-append phosh-session-manager "/libexec/gnome-session-binary")
                   "gnome-session-binary" "--session=phosh-phone-check"
                   "--autostart" #$(file-append session-config "/autostart")))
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
                    (wait (- remaining 1)))))
              ;; Exercise the real session autostart, rather than starting the
              ;; keyboard manually. It must start hidden and accept shell toggles.
              (check-visible "false")
              (for-each
               (lambda (visible)
                 (unless (zero? (system* (string-append #$glib:bin "/bin/gdbus")
                                        "call" "--session" "--dest" "sm.puri.OSK0"
                                        "--object-path" "/sm/puri/OSK0"
                                        "--method" "sm.puri.OSK0.SetVisible" visible))
                   (error "Session OSK did not accept a visibility request" visible))
                 (check-visible visible))
               '("true" "false")))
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
      (setenv "XDG_CONFIG_DIRS" #$session-config)
     (setenv "XDG_SESSION_TYPE" "wayland")
     (setenv "GSETTINGS_BACKEND" "memory")
     (setenv "PULSE_CLIENTCONFIG" #$(plain-file "pulse-client.conf" "autospawn=no\n"))
     (setenv "WLR_BACKENDS" "headless")
     (setenv "WLR_RENDERER" "pixman")
     (setenv "WLR_HEADLESS_OUTPUTS" "1")
     (setenv "PATH" (string-append #$(file-append dbus "/bin") ":"
                                  #$(file-append coreutils "/bin")))
     (unless (zero? (system* #$(file-append coreutils "/bin/timeout") "--kill-after=3" "20"
                            #$(file-append dbus "/bin/dbus-run-session")
                            (string-append "--config-file=" #$location-bus-config) "--"
                            #$location-controller))
       (error "GeoClue bus policy integration failed"))
     ;; Exercise the installed hostname1 daemon used by GSD's chassis query.
     (setenv "XDG_DATA_DIRS" #$(file-append cellbroadcastd "/share"))
     (unless (zero? (system* #$(file-append coreutils "/bin/timeout") "--kill-after=3" "20"
                            #$(file-append dbus "/bin/dbus-run-session") "--"
                            #$platform-controller))
       (error "Phone chassis D-Bus integration failed"))
     (let ((rule (call-with-input-file
                     #$(file-append feedbackd-next "/lib/udev/rules.d/72-feedbackd.rules")
                   get-string-all)))
       (unless (and (string-contains rule #$(file-append feedbackd-next "/libexec/fbd-ledctrl"))
                    (not (string-contains rule "/usr/libexec/fbd-ledctrl")))
         (error "Feedback LED rule does not resolve its installed helper")))
     ;; Real helper, fake sysfs: verify multicolor and pattern attributes get
     ;; group-write access without requiring PinePhone hardware or root.
     (mkdir "led")
     (for-each
      (lambda (attribute)
        (call-with-output-file (string-append "led/" attribute)
          (lambda (port)
            (display (if (string=? attribute "trigger") "none [pattern]\n" "0\n") port)))
        (chmod (string-append "led/" attribute) #o644))
      '("brightness" "multi_intensity" "trigger" "pattern" "repeat" "hw_pattern"))
     (unless (zero? (system* #$(file-append feedbackd-next "/libexec/fbd-ledctrl")
                            "-p" (string-append (getcwd) "/led") "-t" "pattern"
                            "-G" (group:name (getgrgid (getgid)))))
       (error "Feedback LED helper failed to set permissions"))
     (for-each
      (lambda (attribute)
        (unless (= #o664 (stat:perms (stat (string-append "led/" attribute))))
          (error "LED attribute lacks its intended group-only write access" attribute)))
      '("brightness" "multi_intensity" "pattern" "repeat" "hw_pattern"))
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
       (lambda (port)
         (display "GeoClue bus policy, cell broadcasts, handset chassis, LED permissions, locked startup and OSK checks passed.\n" port)))))
