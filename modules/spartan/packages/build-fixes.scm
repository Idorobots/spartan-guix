(define-module (spartan packages build-fixes)
  #:use-module ((gnu packages gettext) #:select (gettext-minimal))
  #:use-module (guix build-system)
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages cortex-a53)
  #:use-module (spartan packages guile-config)
  #:use-module (spartan packages guile-snarf)
  #:use-module (spartan packages guile-time)
  #:export (armhf-package-transform
            aarch64-package-transform
            aarch64-cortex-a53-guile-transform
            armhf-guile-time-transform
            disable-tests-package-transform))

(define (disable-tests-package-transform base system)
  "Disable BASE's tests for any output SYSTEM, preserving other arguments."
  ;; Trivial and raw bootstrap builders have no tests and reject #:tests?.
  (if (memq (build-system-name (package-build-system base)) '(trivial raw))
      base
      (package/inherit base
        (arguments
         (substitute-keyword-arguments (package-arguments base)
           ((#:tests? _ #f) #f))))))

;; Build policies own idempotence; these callbacks describe one recipe fix.
(define (base-package-transform base system)
  (define (is? name version)
    (and (string=? (package-name base) name)
         (string=? (package-version base) version)))
  (cond
   ((string=? (package-name base) "guile")
    (guile-with-native-snarf (guile-with-native-config base)))
   ((is? "guile-avahi" "0.4.1")
    ;; Every test requires an external, already-running Avahi daemon.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:tests? _ #t) #f)))))
   ((is? "poppler" "26.07.0")
    ;; The translation update target invokes xgettext.
    (package/inherit base
      (native-inputs (cons (list "gettext" gettext-minimal)
                           (package-native-inputs base)))))
   ((or (is? "harfbuzz" "11.4.4")
        (is? "cairo" "1.18.4")
        (is? "pango" "1.57.1")
        (is? "gobject-introspection" "1.86.0"))
    ;; Native documentation tools in the base OS graph need these too, including
    ;; x86 tools in an ARM image.  Use the package's effective output platform.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'()) #~(cons "-Dlibdir=lib" #$flags))))))
   ((is? "sudo" "1.9.17p1")
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'())
          #~(cons "--enable-tmpfiles.d=/tmp/dummy" #$flags))))))
   ((string=? (package-name base) "guile-ssh")
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:parallel-tests? _ #t) #f)))))
   (else base)))

(define (aarch64-package-transform base system)
  (base-package-transform base system))

(define (aarch64-cortex-a53-guile-transform base system)
  (if (and (string=? system "aarch64-linux")
           (string=? (package-name base) "guile"))
      (guile-with-cortex-a53-fix base)
      base))

(define (armhf-guile-time-transform base system)
  (if (and (string=? system "armhf-linux")
           (string=? (package-name base) "guile")
           (string-prefix? "3.0." (package-version base)))
      (guile-with-wide-internal-real-time base)
      base))

;; Recommend disable-tests-package-transform: ARMhf substitutes are scarce,
;; and many tests fail under emulation.  Opt-in; apply last.
(define (armhf-package-transform base system)
  (armhf-package-fix (base-package-transform base system) system))

(define (armhf-package-fix base system)
  (define (is? name version)
    (and (string=? system "armhf-linux")
         (string=? (package-name base) name)
         (string=? (package-version base) version)))
  (cond
   ((is? "kbd" "2.5.1")
    ;; scandir's 32-bit directory offsets can overflow on the build filesystem,
    ;; breaking keymap lookup and its tests.  Use the large-file API throughout
    ;; the package instead of disabling the directory-search tests.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'())
          #~(cons "CPPFLAGS=-D_FILE_OFFSET_BITS=64" #$flags))))))
   ((or (is? "glib" "2.86.0")
        (is? "linux-pam" "1.7.2"))
    ;; Meson's host-dependent lib64 default disagrees with Guix's RUNPATH.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'()) #~(cons "-Dlibdir=lib" #$flags))))))
   (else base)))
