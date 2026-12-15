(use-modules (gnu packages base)
             (gnu packages commencement)
             (gnu packages glib)
             (gnu packages gtk)
             ((gnu packages gnome) #:select (dconf libadwaita gsettings-desktop-schemas))
             (gnu packages python)
             (gnu packages textutils)
             (gnu packages xorg)
             (guix gexp)
             (guix packages)
             (guix utils)
             (spartan packages phone-apps)
             ((spartan packages phosh) #:select (phoc)))

(define python-directory
  (string-append "/lib/python" (version-major+minor (package-version python))
                 "/site-packages"))

(define mouse-controller
  (program-file
   "mouse-panel-runtime-check"
   #~(let ((status (system* #$(file-append coreutils "/bin/timeout") "--kill-after=2" "6"
                           #$(file-append gnome-control-center-mobile "/bin/gnome-control-center")
                           "-v" "mouse")))
       (unless (equal? 124 (status:exit-val status))
         (error "Mouse panel exited before the runtime timeout" status))
       (display "Mouse panel stayed running.\n"))))

(computed-file
 "phone-apps-runtime-check"
 #~(begin
     (use-modules (ice-9 textual-ports))
     (mkdir #$output)
     (mkdir "home")
     (mkdir "runtime" #o700)
     (setenv "HOME" (string-append (getcwd) "/home"))
     (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/runtime"))
     (setenv "GSETTINGS_BACKEND" "memory")
     (setenv "PATH" (string-append #$(file-append gcc-toolchain "/bin") ":"
                                  (or (getenv "PATH") "")))
     (setenv "C_INCLUDE_PATH" #$(file-append gcc-toolchain "/include"))
     (setenv "LIBRARY_PATH" #$(file-append gcc-toolchain "/lib"))
     ;; Compile the package's real lookup/parser code, then find and parse both
     ;; installed camera profiles from an unrelated working directory.
     (unless (zero? (system* #$(file-append gcc-toolchain "/bin/gcc")
                            "-I" #$(file-append (package-source megapixels-mobile) "/src")
                            "-I" #$(file-append libdng "/include")
                             "-I" #$(file-append libmegapixels "/include")
                             "-I" #$(file-append libconfig "/include")
                             "-DSYSCONFDIR=\"etc\""
                             (string-append "-DDATADIR=\"" #$megapixels-mobile "/share\"")
                             (string-append "-DCAMERA_CONFIG=\"" #$libmegapixels
                                            "/share/megapixels/config/pine64,pinephone.conf\"")
                            #$(file-append (package-source megapixels-mobile) "/src/dcp.c")
                            #$(local-file "../tests/megapixels-calibration.c")
                             "-L" #$(file-append libdng "/lib")
                             "-L" #$(file-append libconfig "/lib")
                             (string-append "-Wl,-rpath," #$libdng "/lib")
                             (string-append "-Wl,-rpath," #$libconfig "/lib")
                             "-ldng" "-lconfig" "-o" "calibration-check"))
       (error "Megapixels calibration regression failed to compile"))
     (unless (zero? (system* "./calibration-check"))
       (error "Megapixels cannot find or load its installed camera profiles"))
     ;; Importing Portfolio's real entrypoint exercises its installed GI
     ;; wrapper, including the formerly missing cairo-1.0 typelib.
     (unless (zero? (system* #$(file-append xvfb-run-for-tests "/bin/xvfb-run") "-a"
                            #$(file-append portfolio-mobile "/bin/portfolio") "--help"))
        (error "Portfolio's installed entrypoint failed"))
      ;; Its help path imports GStreamer through the installed Python wrapper.
      (unless (zero? (system* #$(file-append megapixels-mobile
                                            "/libexec/megapixels/mpegize.py")))
        (error "Megapixels movie helper failed to import GStreamer"))
     (setenv "GUIX_PYTHONPATH"
             (string-append #$(file-append python-pygobject python-directory) ":"
                            #$(file-append python-pycairo python-directory)))
     (setenv "GI_TYPELIB_PATH"
             (string-join
               (list #$(file-append gtk "/lib/girepository-1.0")
                    #$(file-append gobject-introspection "/lib/girepository-1.0")
                    #$@(map (lambda (input)
                              (file-append (cadr input) "/lib/girepository-1.0"))
                             (package-transitive-propagated-inputs gtk)))
              ":"))
      (setenv "GDK_BACKEND" "x11")
      ;; Match Megapixels 2.1.0's upstream A64 software-rendering selection.
      (setenv "LIBGL_ALWAYS_SOFTWARE" "1")
     (setenv "GTK_A11Y" "none")
      (unless (zero? (system* #$(file-append xvfb-run-for-tests "/bin/xvfb-run") "-a"
                             "-s" "-screen 0 1024x768x24 +extension GLX -noreset"
                             #$(file-append dbus "/bin/dbus-run-session")
                             (string-append "--dbus-daemon="
                                            #$(file-append dbus "/bin/dbus-daemon")) "--"
                             #$(file-append python "/bin/python3")
                             #$(local-file "software-gl-context-check.py")))
        (error "GTK software GL context check failed"))
      ;; Exercise the installed postprocessor and its runtime PATH without a
      ;; camera: upstream's YUV path must copy the JPEG and clean up its burst.
      (mkdir "burst")
      (call-with-output-file "burst/1.jpg"
        (lambda (port) (display "camera-frame" port)))
      (unless (zero? (system* #$(file-append megapixels-mobile
                                            "/share/megapixels/postprocess.sh")
                             "burst" "capture" "0"))
        (error "Megapixels postprocessor failed"))
       (unless (and (not (file-exists? "burst"))
                   (string=? (call-with-input-file "capture.jpg" get-string-all)
                             "camera-frame"))
         (error "Megapixels postprocessor did not preserve the capture"))
     ;; Read and change the accent through the real frontend/backend portal,
     ;; including a libadwaita client that must follow live selection changes.
     (setenv "GI_TYPELIB_PATH"
             (string-append #$(file-append libadwaita "/lib/girepository-1.0") ":"
                            (getenv "GI_TYPELIB_PATH")))
     (setenv "GSETTINGS_BACKEND" "dconf")
     (setenv "GSETTINGS_SCHEMA_DIR" #$(file-append gsettings-desktop-schemas "/share/glib-2.0/schemas"))
     (setenv "GIO_EXTRA_MODULES" #$(file-append dconf "/lib/gio/modules"))
     (setenv "XDG_CURRENT_DESKTOP" "Phosh:GNOME")
     (setenv "XDG_DATA_DIRS"
             (string-join (list #$(file-append xdg-desktop-portal-gtk-mobile "/share")
                                #$(file-append (@ (gnu packages freedesktop) xdg-desktop-portal) "/share")
                                #$(file-append dconf "/share")) ":"))
     (unless (zero? (system* #$(file-append xvfb-run-for-tests "/bin/xvfb-run") "-a"
                            #$(file-append dbus "/bin/dbus-run-session")
                            (string-append "--dbus-daemon=" #$(file-append dbus "/bin/dbus-daemon")) "--"
                            #$(file-append python "/bin/python3")
                            #$(local-file "portal-accent-check.py")
                            #$(file-append xdg-desktop-portal-gtk-mobile "/libexec/xdg-desktop-portal-gtk")
                            #$(file-append (@ (gnu packages freedesktop) xdg-desktop-portal)
                                           "/libexec/xdg-desktop-portal")))
       (error "Accent color portal integration failed"))
     (setenv "GSETTINGS_BACKEND" "memory")
     (unsetenv "GSETTINGS_SCHEMA_DIR")
     (setenv "GDK_BACKEND" "wayland")
     (setenv "XDG_SESSION_TYPE" "wayland")
     (setenv "GSK_RENDERER" "cairo")
     (setenv "WLR_BACKENDS" "headless")
     (setenv "WLR_RENDERER" "pixman")
     (setenv "WLR_HEADLESS_OUTPUTS" "1")
     (let* ((log (string-append #$output "/mouse-panel.log"))
            (status
             (with-output-to-file log
               (lambda ()
                 (parameterize ((current-error-port (current-output-port)))
                   (system* #$(file-append coreutils "/bin/timeout") "--kill-after=2" "20"
                            #$(file-append dbus "/bin/dbus-run-session")
                            (string-append "--dbus-daemon=" #$(file-append dbus "/bin/dbus-daemon")) "--"
                            #$(file-append phoc "/bin/phoc") "-E" #$mouse-controller))))))
       (unless (and (zero? status)
                    (string-contains (call-with-input-file log get-string-all)
                                     "Mouse panel stayed running."))
         (display (call-with-input-file log get-string-all))
         (error "GNOME Settings mouse panel failed")))
     (call-with-output-file (string-append #$output "/result")
        (lambda (port)
           (display "Camera calibration, Portfolio, software GL, postprocessing, accent portal and mouse panel checks passed.\n" port)))))
