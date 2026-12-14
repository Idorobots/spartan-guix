(use-modules (gnu packages base)
             (gnu packages glib)
             (gnu packages gtk)
             (gnu packages python)
             (gnu packages xorg)
             (guix gexp)
             (guix packages)
             (guix utils)
             (spartan packages phone-apps))

(define gtk-gles2 (@@ (spartan packages phone-apps) gtk-for-gles2))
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
     ;; Importing Portfolio's real entrypoint exercises its installed GI
     ;; wrapper, including the formerly missing cairo-1.0 typelib.
     (unless (zero? (system* #$(file-append xvfb-run-for-tests "/bin/xvfb-run") "-a"
                            #$(file-append portfolio-mobile "/bin/portfolio") "--help"))
       (error "Portfolio's installed entrypoint failed"))
     (setenv "GUIX_PYTHONPATH"
             (string-append #$(file-append python-pygobject python-directory) ":"
                            #$(file-append python-pycairo python-directory)))
     (setenv "GI_TYPELIB_PATH"
             (string-join
              (list #$(file-append gtk-gles2 "/lib/girepository-1.0")
                    #$(file-append gobject-introspection "/lib/girepository-1.0")
                    #$@(map (lambda (input)
                              (file-append (cadr input) "/lib/girepository-1.0"))
                            (package-transitive-propagated-inputs gtk-gles2)))
              ":"))
     (setenv "GSK_RENDERER" "cairo")
     (setenv "GDK_DISABLE" "gl-api,vulkan")
     (setenv "GDK_BACKEND" "x11")
     (setenv "LIBGL_ALWAYS_SOFTWARE" "1")
     (setenv "MESA_GLES_VERSION_OVERRIDE" "2.0")
     (setenv "GTK_A11Y" "none")
      (unless (zero? (system* #$(file-append xvfb-run-for-tests "/bin/xvfb-run") "-a"
                             "-s" "-screen 0 1024x768x24 +extension GLX -noreset"
                             #$(file-append dbus "/bin/dbus-run-session")
                             (string-append "--dbus-daemon="
                                            #$(file-append dbus "/bin/dbus-daemon")) "--"
                             #$(file-append python "/bin/python3")
                            #$(local-file "gles2-context-check.py")))
       (error "GTK GLES2 context check failed"))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "Portfolio import and GTK GLES2 context checks passed.\n" port)))))
