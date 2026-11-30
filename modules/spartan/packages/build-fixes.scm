(define-module (spartan packages build-fixes)
  #:use-module ((gnu packages gettext) #:select (gettext-minimal))
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages cortex-a53)
  #:use-module (spartan packages guile-config)
  #:use-module (spartan packages guile-snarf)
  #:export (armhf-package-transform
            aarch64-package-transform
            aarch64-cortex-a53-package-transform))

;; A recipe can be visited as a native candidate and as a cross recipe.  Keep
;; transforms idempotent without duplicating flags, phases, inputs or patches.
;; Properties do not change derivations; the context-sensitive SDK fields stay
;; deferred and are evaluated in the eventual native/cross build context.
(define (transform-once key transform base system)
  (let ((key (cons key system)))
    (if (member key (or (assq-ref (package-properties base) 'spartan-transforms) '()))
        base
        (let ((selected (transform base system)))
          (if (eq? selected base)
              base
              (package/inherit selected
                (properties
                 (acons 'spartan-transforms
                        (cons key (or (assq-ref (package-properties selected) 'spartan-transforms) '()))
                        (package-properties selected)))))))))

(define (base-package-transform base system)
  (transform-once 'base base-package-fix base system))

(define (base-package-fix base system)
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

(define (aarch64-cortex-a53-package-transform base system)
  (let ((base (aarch64-package-transform base system)))
    (if (and (string=? system "aarch64-linux")
             (string=? (package-name base) "guile"))
        (transform-once 'cortex-a53
                        (lambda (p system) (guile-with-cortex-a53-fix p)) base system)
        base)))

(define (armhf-package-transform base system)
  (transform-once 'armhf armhf-package-fix (base-package-transform base system) system))

(define (armhf-package-fix base system)
  (define (is? name version)
    (and (string=? system "armhf-linux")
         (string=? (package-name base) name)
         (string=? (package-version base) version)))
  (cond
   ((or (is? "util-linux" "2.42.2")
        (is? "util-linux-with-udev" "2.42.2"))
    ;; Enable upstream's QEMU guards for host /proc flags and signal numbers.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:make-flags flags #~'()) #~(cons "QEMU_USER=1" #$flags))))))
   ((is? "kbd" "2.5.1")
    ;; scandir's 32-bit directory offsets can overflow on the build filesystem,
    ;; breaking keymap lookup and its tests.  Use the large-file API throughout
    ;; the package instead of disabling the directory-search tests.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'())
          #~(cons "CPPFLAGS=-D_FILE_OFFSET_BITS=64" #$flags))))))
   ((is? "glib" "2.86.0")
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ;; Retain the libdir correction alongside the test fallback.
         ((#:configure-flags flags #~'()) #~(cons "-Dlibdir=lib" #$flags))
         ((#:phases phases #~%standard-phases)
          #~(modify-phases #$phases
              (add-after 'disable-failing-tests 'skip-qemu-incompatible-tests
                (lambda _
                  ;; QEMU user emulation cannot provide the native RLIMIT_NPROC
                  ;; failure semantics or ptrace support these subtests require.
                  ;; Keep the remaining thread, thread-pool and subprocess tests.
                  (substitute* '("glib/tests/thread.c"
                                 "glib/tests/thread-pool.c"
                                 "gio/tests/gsubprocess.c")
                    (("[ \t]*g_test_add_func.*\"/(thread/thread4|thread_pool/pool_fail|gsubprocess/exit-status/trapped)\".*;")
                     ""))))))))))
   ((is? "linux-pam" "1.7.2")
    ;; Meson's host-dependent lib64 default disagrees with Guix's RUNPATH.
    (package/inherit base
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags #~'()) #~(cons "-Dlibdir=lib" #$flags))))))
   ((is? "libgpg-error" "1.61")
    ;; ARM hard float has no wider long double: LDBL_MAX equals DBL_MAX.
    (package/inherit base
      (source
       (origin (inherit (package-source base))
         (patches
          (append (origin-patches (package-source base))
                  (list (local-file
                         (canonicalize-path
                          (search-path %load-path
                                       "spartan/patches/libgpg-error-armhf-t-printf.patch"))))))))))
   (else base)))
