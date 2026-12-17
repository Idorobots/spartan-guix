;;; Optional phone applications, reusing Guix's upstream sources and recipes.
;;; SPDX-License-Identifier: GPL-3.0-or-later

(define-module (spartan packages phone-apps)
  #:use-module ((gnu packages compression) #:select (xz zlib))
  #:use-module ((gnu packages freedesktop) #:select (xdg-desktop-portal-gtk))
  #:use-module ((gnu packages geo) #:select (gnome-maps))
  #:use-module ((gnu packages gnome)
                #:select (calls gnome-contacts gnome-control-center geoclue
                          gsettings-desktop-schemas))
  #:use-module ((gnu packages gnome-xyz) #:select (portfolio megapixels))
  #:use-module ((gnu packages glib) #:select (gobject-introspection python-pygobject))
  #:use-module ((gnu packages gperf) #:select (gperf))
  #:use-module ((gnu packages gstreamer)
                #:select (gstreamer gst-plugins-base gst-plugins-good gst-plugins-ugly))
  #:use-module ((gnu packages image) #:select (libjpeg-turbo libtiff))
  #:use-module ((gnu packages man) #:select (scdoc))
  #:use-module ((gnu packages messaging) #:select (chatty purple-mm-sms))
  #:use-module ((gnu packages pkg-config) #:select (pkg-config))
  #:use-module ((gnu packages pulseaudio) #:select (pulseaudio))
  #:use-module ((gnu packages python) #:select (python))
  #:use-module ((gnu packages textutils) #:select (libconfig))
  #:use-module ((gnu packages xorg) #:select (xvfb-run-for-tests))
  #:use-module (guix build-system meson)
  #:use-module (guix gexp)
  #:use-module (guix git-download)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages mobile-broadband)
  #:use-module ((spartan packages phosh) #:select (feedbackd-next))
  #:export (chatty-mobile calls-mobile portfolio-mobile megapixels-mobile gnome-maps-mobile
            gnome-control-center-mobile geoclue-mobile xdg-desktop-portal-gtk-mobile
            libmegapixels libdng)
  ;; Contacts needs no mobile-specific changes.  Re-export the original package
  ;; so a host can select all three applications from this module.
  #:re-export (gnome-contacts))

(define (with-managed-test-display base)
  ;; The inherited pre-check phases leave Xvfb running with the build log open
  ;; on builders without PID namespaces.  Guix's xvfb-run helper owns the
  ;; display's lifetime on both test success and failure.
  (package
    (inherit base)
    (native-inputs
     (modify-inputs (package-native-inputs base)
       (append xvfb-run-for-tests)))
    (arguments
     (substitute-keyword-arguments (package-arguments base)
       ((#:phases phases)
        #~(modify-phases #$phases
            (replace 'pre-check
              (lambda* (#:key tests? #:allow-other-keys)
                (when tests?
                  (setenv "HOME" (getcwd))
                  (let ((runtime (string-append (getcwd) "/test-runtime")))
                    (mkdir runtime #o700)
                    (setenv "XDG_RUNTIME_DIR" runtime)))))
            (replace 'check
              (lambda* (#:key tests? test-options parallel-tests? #:allow-other-keys)
                (when tests?
                  (setenv "MESON_TESTTHREADS"
                          (if parallel-tests? (number->string (parallel-job-count)) "1"))
                  (apply invoke "xvfb-run" "-a" "meson" "test"
                         "--print-errorlogs" "-t" "0" test-options))))))))))

(define purple-mm-sms-mobile
  (package
    (inherit purple-mm-sms)
    (name "purple-mm-sms-mobile")
    (inputs
     (modify-inputs (package-inputs purple-mm-sms)
       (replace "modem-manager" modem-manager-next)))))

(define portfolio-mobile
  (package
    (inherit portfolio)
    (name "portfolio-mobile")
    ;; GTK's GIR depends on cairo-1.0, supplied by gobject-introspection, not
    ;; by Cairo itself.  It must be a runtime input for Portfolio's GI wrapper.
    (inputs
     (modify-inputs (package-inputs portfolio)
        (append gobject-introspection)))))

(define gnome-maps-mobile
  (package
    (inherit gnome-maps)
    (arguments
     (substitute-keyword-arguments (package-arguments gnome-maps)
       ((#:phases phases)
        #~(modify-phases #$phases
            (add-after 'glib-or-gtk-wrap 'fix-dbus-activation
              (lambda _
                ;; gapplication activates the D-Bus service.  That service must
                ;; enter the GI/GSettings wrapper, not the share/gnome-maps script.
                (substitute* (string-append #$output
                                           "/share/dbus-1/services/org.gnome.Maps.service")
                  (((string-append #$output "/share/gnome-maps/org.gnome.Maps"))
                   (string-append #$output "/bin/gnome-maps")))))))))))

(define gnome-control-center-mobile
  (package
    (inherit gnome-control-center)
    (native-inputs
     (modify-inputs (package-native-inputs gnome-control-center)
       (append xvfb-run-for-tests)))
    (inputs
     (modify-inputs (package-inputs gnome-control-center)
       (append gstreamer gst-plugins-base gst-plugins-good)))
    (arguments
     (substitute-keyword-arguments (package-arguments gnome-control-center)
       ((#:phases phases)
        #~(modify-phases #$phases
            (replace 'check
              (lambda* (#:key tests? test-options #:allow-other-keys)
                (when tests?
                  (setenv "HOME" (getcwd))
                  (setenv "DBUS_FATAL_WARNINGS" "0")
                  (setenv "NO_AT_BRIDGE" "1")
                  (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/test-runtime"))
                  (mkdir (getenv "XDG_RUNTIME_DIR") #o700)
                  (apply invoke "xvfb-run" "-a" "dbus-run-session" "--"
                         "meson" "test" "--print-errorlogs" test-options))))
            (add-after 'glib-or-gtk-wrap 'wrap-gstreamer
              (lambda _
                ;; Mouse/touchpad illustrations construct GstPlay/playbin3.
                ;; Without its runtime plugins, opening the panel traps.
                (wrap-program (string-append #$output "/bin/gnome-control-center")
                  `("GST_PLUGIN_SYSTEM_PATH" prefix (,(getenv "GST_PLUGIN_SYSTEM_PATH"))))))))))))

(define geoclue-mobile
  (package
    (inherit geoclue)
    (inputs
     (modify-inputs (package-inputs geoclue)
       (append gsettings-desktop-schemas)))
    (arguments
     (substitute-keyword-arguments (package-arguments geoclue)
       ((#:configure-flags flags #~'())
        ;; wrapped-dbus-service retains /etc, but not /share/dbus-1/system.d.
        ;; Keep the daemon's bus ownership/call policy in the retained tree.
        #~(cons* "--libdir=lib"
                 (string-append "-Ddbus-sys-dir=" #$output "/etc/dbus-1/system.d")
                 #$flags))
       ((#:phases phases '%standard-phases)
        #~(modify-phases #$phases
            (add-after 'install 'wrap-gio-runtime
              (lambda* (#:key inputs outputs #:allow-other-keys)
                ;; The daemon has no login profile.  libsoup needs the
                ;; glib-networking TLS module for the HTTPS Wi-Fi geolocation
                ;; query; its proxy resolver also needs the GNOME proxy schemas.
                ;; Without schemas, constructing the web source traps at startup.
                (wrap-program (string-append #$output "/libexec/geoclue")
                  `("GIO_EXTRA_MODULES" prefix
                    (,(string-append (assoc-ref inputs "glib-networking")
                                     "/lib/gio/modules")))
                  `("XDG_DATA_DIRS" prefix
                    (,(string-append (assoc-ref inputs "gsettings-desktop-schemas")
                                     "/share"))))))))))))

(define xdg-desktop-portal-gtk-mobile
  (package
    (inherit xdg-desktop-portal-gtk)
    (source
     (origin
       (inherit (package-source xdg-desktop-portal-gtk))
       (patches
        (append (origin-patches (package-source xdg-desktop-portal-gtk))
                (list (local-file
                       (canonicalize-path
                        (search-path %load-path
                                     "spartan/patches/portal-gtk-accent-color.patch"))))))))))

(define libmegapixels
  (package
    (name "libmegapixels")
    (version "0.2.3")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.com/megapixels-org/libmegapixels")
             (commit version)))
        (file-name (git-file-name name version))
        (sha256 (base32 "0mrpnx6p57xmp2paipjkxjp3x6bh32m528zazfnhdcy0aa66d1k1"))
        (patches
         (list (local-file
                (canonicalize-path
                 (search-path %load-path "spartan/patches/libmegapixels-open-cleanup.patch")))))))
    (build-system meson-build-system)
    (arguments (list #:configure-flags #~(list "--libdir=lib")))
    (native-inputs (list pkg-config))
    (inputs (list libconfig))
    (home-page "https://gitlab.com/megapixels-org/libmegapixels")
    (synopsis "Camera configuration and control library for Megapixels")
    (description "This library provides camera discovery, device configurations,
capture pipelines and automatic camera controls for Megapixels.")
    (license license:gpl3+)))

(define libdng
  (package
    (name "libdng")
    (version "0.2.2")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.com/megapixels-org/libdng")
             (commit version)))
       (file-name (git-file-name name version))
       (sha256 (base32 "1x0ifykvhqiq47xgmxplfcc2g3194y7ck3x7kkkp28zvmpj37b6q"))))
    (build-system meson-build-system)
    (arguments (list #:configure-flags #~(list "--libdir=lib")))
    (native-inputs (list pkg-config scdoc))
    (inputs (list libtiff libjpeg-turbo xz zlib))
    (home-page "https://gitlab.com/megapixels-org/libdng")
    (synopsis "Read and write Digital Negative images")
    (description "This library wraps libtiff to read and write DNG images and
camera profiles.  It includes tools for creating and inspecting raw images.")
    (license license:expat)))

(define megapixels-mobile
  (package
    (inherit megapixels)
    (name "megapixels-mobile")
    (version "2.1.0")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.com/megapixels-org/Megapixels")
             (commit version)))
       (file-name (git-file-name name version))
        (sha256 (base32 "1lgdvnlgmalns535rd51ldq5pgysq759p0cmb0j4bixpx1yvqwby"))
        (patches
         (map (lambda (name)
                (local-file
                 (canonicalize-path
                  (search-path %load-path (string-append "spartan/patches/" name)))))
              '("megapixels-open-error.patch" "megapixels-calibration-search.patch"
                "megapixels-preview-fallback.patch")))))
    (native-inputs
     (modify-inputs (package-native-inputs megapixels)
       (append gperf)))
    (inputs
     (modify-inputs (package-inputs megapixels)
       (append libmegapixels libdng libjpeg-turbo pulseaudio python python-pygobject
               gstreamer gst-plugins-base gst-plugins-good gst-plugins-ugly)))
    ;; 2.1.0 selects software GL on the A64 before initializing stock GTK.
    (arguments
     (substitute-keyword-arguments (package-arguments megapixels)
        ((#:glib-or-gtk? _ #f) #t)
        ((#:phases phases)
         #~(modify-phases #$phases
             (add-after 'glib-or-gtk-wrap 'wrap-movie-tools
               (lambda* (#:key inputs outputs #:allow-other-keys)
                 (wrap-program (string-append (assoc-ref outputs "out")
                                              "/share/megapixels/movie.sh")
                   `("PATH" prefix (,(string-append (assoc-ref inputs "coreutils") "/bin"))))
                 (wrap-program (string-append (assoc-ref outputs "out")
                                              "/libexec/megapixels/mpegize.py")
                   `("GUIX_PYTHONPATH" prefix
                     (,(string-append (assoc-ref inputs "python-pygobject")
                                      "/lib/python"
                                      #$(version-major+minor (package-version python))
                                      "/site-packages")))
                   `("GI_TYPELIB_PATH" prefix (,(getenv "GI_TYPELIB_PATH")))
                   `("GST_PLUGIN_SYSTEM_PATH" prefix (,(getenv "GST_PLUGIN_SYSTEM_PATH")))
                   `("PATH" prefix
                     ,(map (lambda (name)
                             (string-append (assoc-ref inputs name) "/bin"))
                           '("coreutils" "imagemagick" "libraw"))))))))))))

(define chatty-mobile
  (package
    (inherit (with-managed-test-display chatty))
    (name "chatty-mobile")
    (source
     (origin
       (inherit (package-source chatty))
       (patches
        (append (origin-patches (package-source chatty))
                (list (local-file
                       (canonicalize-path
                        (search-path %load-path
                                     "spartan/patches/chatty-eds-vcard-fields.patch"))))))))
    (inputs
     (modify-inputs (package-inputs chatty)
       (replace "feedbackd" feedbackd-next)
       (replace "modem-manager" modem-manager-next)
       (replace "purple-mm-sms" purple-mm-sms-mobile)))))

(define calls-mobile
  (package
    (inherit (with-managed-test-display calls))
    (name "calls-mobile")
    (inputs
     (modify-inputs (package-inputs calls)
       (replace "feedbackd" feedbackd-next)
       (replace "modem-manager" modem-manager-next)))))
