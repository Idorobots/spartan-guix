;;; Optional phone applications, reusing Guix's upstream sources and recipes.
;;; SPDX-License-Identifier: GPL-3.0-or-later

(define-module (spartan packages phone-apps)
  #:use-module ((gnu packages gnome) #:select (calls gnome-contacts))
  #:use-module ((gnu packages gnome-xyz) #:select (portfolio megapixels))
  #:use-module ((gnu packages glib) #:select (gobject-introspection))
  #:use-module ((gnu packages gtk) #:select (gtk))
  #:use-module ((gnu packages guile) #:select (guile-3.0-latest))
  #:use-module ((gnu packages messaging) #:select (chatty purple-mm-sms))
  #:use-module ((gnu packages xorg) #:select (xvfb-run-for-tests))
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages mobile-broadband)
  #:use-module ((spartan packages phosh) #:select (feedbackd-next))
  #:export (chatty-mobile calls-mobile portfolio-mobile megapixels-mobile)
  ;; Contacts needs no mobile-specific changes.  Re-export the original package
  ;; so a host can select all three applications from this module.
  #:re-export (gnome-contacts))

(define (with-managed-test-display base)
  ;; The inherited pre-check phases leave Xvfb running with the build log open
  ;; on builders without PID namespaces.  xvfb-run owns the display's lifetime
  ;; on both test success and failure, and avoids a fixed display-number clash.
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
                  ;; Preserve the standard Meson test options and timeout policy.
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

(define gtk-for-gles2
  (let ((base (with-managed-test-display gtk)))
    (package
      (inherit base)
      (name "gtk-for-gles2")
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'()) #~(cons "--libdir=lib" #$flags))
         ;; Only GDK's context negotiation changes. Keep its upstream suite and
         ;; exercise a real GLES2 GtkGLArea in ci/phone-apps-runtime-check.scm.
         ((#:test-options flags #~'())
          #~(cons "--suite=gtk:gdk"
                  ((@ (srfi srfi-1) remove)
                   (lambda (flag) (string=? flag "--suite=gtk")) #$flags)))
         ((#:phases phases)
          #~(modify-phases #$phases
              (add-after 'pre-check 'set-gtk-test-environment
                (lambda* (#:key tests? inputs #:allow-other-keys)
                  (when tests?
                    (setenv "DBUS_FATAL_WARNINGS" "0")
                    (setenv "TZDIR" (search-input-directory inputs "share/zoneinfo")))))))))
      ;; GTK 4.22 raises GDK's GLES minimum to 3.0 even for applications which
      ;; render their UI with Cairo. Lima (Mali-400) supports GLES 2.0. Restore
      ;; GDK's GLES2 contexts for Megapixels' own GLES2 preview; do not lower the
      ;; requirements of GTK's GL renderer or change GTK for other applications.
      (source
       (origin
         (inherit (package-source gtk))
         (patch-guile guile-3.0-latest)
         (modules '((guix build utils)))
         (snippet
          #~(begin
              #$(origin-snippet (package-source gtk))
              (substitute* "gdk/gdkglversionprivate.h"
                (("#define GDK_GL_MIN_GLES_VERSION GDK_GL_VERSION_INIT \\(3, 0\\)")
                 "#define GDK_GL_MIN_GLES_VERSION GDK_GL_VERSION_INIT (2, 0)")
                (("  GDK_GL_VERSION_INIT \\(3, 0\\),")
                 (string-append "  GDK_GL_VERSION_INIT (3, 0),\n"
                                "  GDK_GL_VERSION_INIT (2, 0),")))
              ;; Omitting EGL_RENDERABLE_TYPE implicitly requests GLES1, which
              ;; is not available in all Mesa builds. Explicitly request GLES2.
              (substitute* "gdk/gdkdisplay.c"
                (("  attrs\\[i\\+\\+\\] = EGL_SURFACE_TYPE;")
                 (string-append
                  "  attrs[i++] = EGL_RENDERABLE_TYPE;\n"
                  "  attrs[i++] = EGL_OPENGL_ES2_BIT;\n\n"
                  "  attrs[i++] = EGL_SURFACE_TYPE;"))))))))))

(define megapixels-mobile
  (package
    (inherit megapixels)
    (name "megapixels-mobile")
    (inputs
     (modify-inputs (package-inputs megapixels)
       (replace "gtk" gtk-for-gles2)))
    (arguments
     (substitute-keyword-arguments (package-arguments megapixels)
       ((#:glib-or-gtk? _ #f) #t)
       ((#:phases phases)
        #~(modify-phases #$phases
            (add-after 'glib-or-gtk-wrap 'select-gles2-preview
              (lambda _
                (wrap-program (string-append #$output "/bin/megapixels")
                  ;; GTK's controls use CPU rendering. The application's
                  ;; camera preview still uses Lima's accelerated GLES2 path.
                  '("GSK_RENDERER" = ("cairo"))
                  '("GDK_DISABLE" "," prefix ("gl-api" "vulkan")))))))))))

(define chatty-mobile
  (package
    (inherit (with-managed-test-display chatty))
    (name "chatty-mobile")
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
