(use-modules (gnu packages base)
             (gnu packages commencement)
             (gnu packages glib)
             (gnu packages gtk)
             (gnu packages python)
             (gnu packages xorg)
             (guix gexp)
             (guix packages)
             (guix utils)
             (spartan packages phone-apps))

(define python-directory
  (string-append "/lib/python" (version-major+minor (package-version python))
                 "/site-packages"))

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
                            "-DSYSCONFDIR=\"etc\""
                            (string-append "-DDATADIR=\"" #$megapixels-mobile "/share\"")
                            #$(file-append (package-source megapixels-mobile) "/src/dcp.c")
                            #$(local-file "../tests/megapixels-calibration.c")
                            "-L" #$(file-append libdng "/lib")
                            (string-append "-Wl,-rpath," #$libdng "/lib")
                            "-ldng" "-o" "calibration-check"))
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
     (call-with-output-file (string-append #$output "/result")
        (lambda (port)
          (display "Portfolio import, software GL and Megapixels postprocessing checks passed.\n" port)))))
