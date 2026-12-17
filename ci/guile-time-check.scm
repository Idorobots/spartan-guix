;; Requires transparent ARMhf execution on the builder; only child clocks change.
;; guix build -L modules --target=arm-linux-gnueabihf --no-grafts -f ci/guile-time-check.scm
(use-modules (gnu packages base)
             (gnu packages guile)
             (gnu packages guile-xyz)
             (guix gexp)
             (guix packages)
             (guix utils)
             (spartan packages guile-time))

(package
  (inherit hello)
  (name "guile-wide-time-check")
  (source #f)
  (native-inputs (list coreutils))
  (inputs
   (list (list "guile-3.0.9" (guile-with-wide-internal-real-time guile-3.0))
         (list "guile-3.0.11" (guile-with-wide-internal-real-time guile-3.0-latest))
         (list "fibers" guile-fibers-1.1)))
  (arguments
   (list
    #:phases
    #~(modify-phases %standard-phases
        (delete 'unpack)
        (delete 'bootstrap)
        (delete 'configure)
        (replace 'build
          (lambda _
            (invoke #$(cc-for-target) "-shared" "-fPIC" "-Wall" "-Wextra" "-Werror"
                    #$(local-file "../tests/runtime/guile-time.c") "-ldl"
                    "-o" "clock.so")))
        (replace 'check
          (lambda* (#:key inputs native-inputs #:allow-other-keys)
            (define timeout
              (search-input-file (or native-inputs inputs) "/bin/timeout"))
            (define fibers (assoc-ref inputs "fibers"))
            (for-each
             (lambda (label)
               ;; env is the native runner's program; the preloaded library is
               ;; ARMhf and must only be loaded by the target Guile.
               (invoke timeout "60"
                       (search-input-file (or native-inputs inputs) "/bin/env")
                       (string-append "LD_PRELOAD=" (getcwd) "/clock.so")
                       (string-append (assoc-ref inputs label) "/bin/guile")
                       "--no-auto-compile"
                       "-L" (string-append fibers "/share/guile/site/3.0")
                       "-C" (string-append fibers "/lib/guile/3.0/site-ccache")
                       #$(local-file "../tests/runtime/guile-time-probe.scm")))
             '("guile-3.0.9" "guile-3.0.11"))))
        (replace 'install
          (lambda* (#:key outputs #:allow-other-keys)
            (mkdir-p (assoc-ref outputs "out"))
            (call-with-output-file (string-append (assoc-ref outputs "out") "/result")
              (lambda (port) (display "Both ARMhf Guile variants passed.\n" port)))))))))
