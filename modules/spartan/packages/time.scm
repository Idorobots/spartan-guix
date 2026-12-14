;;; SPDX-License-Identifier: GPL-3.0-or-later
(define-module (spartan packages time)
  #:use-module (gnu packages admin)
  #:use-module (gnu packages base)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages guile)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages polkit)
  #:use-module (guix build-system meson)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:export (shepherd-timedated make-shepherd-timedated timedated-ntp-control))

(define* (timedated-ntp-control #:optional (socket "/var/run/shepherd/socket"))
  ;; Use Shepherd's structured protocol; `herd status' succeeds for stopped
  ;; services too, and its human-readable output is locale-dependent.
  (with-extensions (list shepherd)
    (program-file
     "timedated-ntp-control"
     #~(begin
         (use-modules (shepherd comm) (ice-9 match))
         (alarm 10)
         (exit
          (catch #t
            (lambda ()
              (let ((action (string->symbol (cadr (command-line)))))
                (unless (memq action '(start stop status)) (error "Invalid NTP action"))
                (let ((port (open-connection #$socket)))
                  (write-command (shepherd-command action 'chronyd) port)
                  (match (read port)
                    (('reply ('version 0 _ ...) ('result result) ('error #f) _)
                     (close-port port)
                     (if (eq? action 'status)
                         (if (cadr (assq 'running (cdar result))) 0 1)
                         (if (or (eq? action 'stop) (and result (car result))) 0 2)))
                    (_ 2)))))
            (lambda _ 2))))
     #:guile guile-3.0-latest)))

(define* (make-shepherd-timedated #:optional (control (timedated-ntp-control))
                                #:key (sysconfdir "/etc"))
  (package
    (name "shepherd-timedated")
    (version "1.5.0")
    (source
     (origin
       (method url-fetch)
       (uri (string-append
             "https://gitlab.com/api/v4/projects/postmarketOS%2Fopenrc-settingsd/"
             "repository/archive.tar.gz?sha=1ff05f4f6e1dd75036d673a726fd96de03ab62ae"))
       (file-name (string-append name "-" version ".tar.gz"))
       (sha256 (base32 "0w18war2al6r4w2kn8587k45xmggijiamnxz07956j6s8yz83ss0"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:tests? #f                       ;upstream has no tests
      #:configure-flags #~'("--libdir=lib" "-Dopenrc=disabled" "-Denv-update=")
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'use-shepherd
            (lambda _
              (use-modules (ice-9 textual-ports))
              (let* ((file "src/timedated.c")
                     (text (call-with-input-file file get-string-all))
                     (start (string-contains text "/* Return the ntp rc service"))
                     (end (string-contains text "struct invoked_set_time {"))
                     (backend (call-with-input-file
                                  #$(local-file (canonicalize-path
                                                 (search-path %load-path
                                                  "spartan/files/time/shepherd-ntp.c")))
                                get-string-all)))
                (unless (and start end) (error "timedated backend boundaries changed"))
                (call-with-output-file file
                  (lambda (port)
                    (display (substring text 0 start) port)
                    (display backend port)
                    (display (substring text end) port))))
              (substitute* "src/timedated.c"
                (("@NTP_CONTROL@") #$control)
                (("#define ZONEINFODIR.*")
                 (string-append "#define ZONEINFODIR \"" #$tzdata "/share/zoneinfo\"\n"))
                (("    if \\(!set_timezone_file \\(identifier, error\\)\\) \\{")
                 "    g_autofree gchar *zone = g_build_filename (ZONEINFODIR, identifier, NULL);\n    if (g_path_is_absolute (identifier) || strstr (identifier, \"..\") || !g_file_test (zone, G_FILE_TEST_IS_REGULAR)) {\n        g_set_error (error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT, \"Invalid timezone identifier\");\n        return FALSE;\n    }\n    if (!set_timezone_file (identifier, error)) {")
                (("timedate1 = openrc_settingsd_timedated_timedate1_skeleton_new \\(\\);")
                 "timedate1 = openrc_settingsd_timedated_timedate1_skeleton_new ();\n    update_ntp_state (NULL);\n    g_timeout_add_seconds (30, update_ntp_state, NULL);"))
              (substitute* "data/org.freedesktop.timedate1.xml"
                (("<property name=\"NTP\"")
                 "<property name=\"CanNTP\" type=\"b\" access=\"read\"/>\n        <property name=\"NTPSynchronized\" type=\"b\" access=\"read\"/>\n        <property name=\"NTP\""))
              ;; Only timedate1: do not compete with Guix's hostnamed/localed.
              (substitute* "src/main.c"
                (("    hostnamed_init \\(read_only\\);") "")
                (("    localed_init \\(read_only\\);") "")
                (("    hostnamed_destroy \\(\\);") "")
                (("    localed_destroy \\(\\);") "")
                (("components_started < 3") "components_started < 1"))
              (substitute* "meson.build"
                (("conf_data.set\\('SYSCONFDIR'.*")
                 (string-append "conf_data.set('SYSCONFDIR', '\"" #$sysconfdir "\"')\n"))
                (("dbus_dep.get_pkgconfig_variable\\('interfaces_dir'\\)")
                 "get_option('prefix') / 'share/dbus-1/interfaces'")
                (("dbus_dep.get_pkgconfig_variable\\('system_bus_services_dir'\\)")
                 "get_option('prefix') / 'share/dbus-1/system-services'")
                (("dbus_dep.get_pkgconfig_variable\\('datadir'\\)")
                 "get_option('prefix') / 'share'")
                (("polkit_dep.get_pkgconfig_variable\\('actiondir'\\)")
                 "get_option('prefix') / 'share/polkit-1/actions'"))))
          (add-after 'install 'remove-other-interfaces
            (lambda _
              (for-each
               (lambda (name)
                 (delete-file (string-append #$output "/share/dbus-1/system-services/"
                                             name ".service"))
                 (delete-file (string-append #$output "/share/polkit-1/actions/"
                                             name ".policy")))
               '("org.freedesktop.hostname1" "org.freedesktop.locale1")))))))
    (native-inputs (list pkg-config `(,glib "bin")))
    (inputs (list dbus glib polkit))
    (home-page "https://gitlab.com/postmarketOS/openrc-settingsd")
    (synopsis "Date and time D-Bus service backed by Shepherd")
    (description "This adapts OpenRC-settingsd's Polkit-authorized timedate1
implementation to control a Shepherd-managed Chrony service.  It provides the
Date and Time settings interface without systemd or OpenRC as init system.")
    (license license:gpl2+)))

(define shepherd-timedated (make-shepherd-timedated))
