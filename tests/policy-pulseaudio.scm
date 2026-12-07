;;; Regression model for the PulseAudio drift on the Spartan Kossel image.
;;;
;;; The failed image had a cached parent whose declared dependency was rewritten
;;; into a different native recipe before the parent's own substitute check.
;;; Native-original-first ordering must stop at the parent hit, leaving the
;;; child's recipe, inputs and availability query untouched.

(use-modules (guix build-system)
             (guix build-system trivial)
             (guix derivations)
             (guix gexp)
             (guix packages)
             (guix store)
             (guix utils)
             (ice-9 match)
             (spartan packages mixed)
             (spartan system build-policy)
             (srfi srfi-64))

(define available? (@@ (spartan packages mixed) %native-outputs-available?))

(define* (fixture name #:optional (inputs '()))
  (package
    (name name) (version "1") (source #f)
    (build-system trivial-build-system)
    (inputs inputs)
    (arguments (list #:builder #~(mkdir #$output)))
    (home-page "https://example.org") (synopsis "PulseAudio drift fixture")
    (description "Derivation-only build-policy fixture.") (license #f)))

(test-begin "policy-pulseaudio")

(test-assert "a cached parent never rewrites its drifted declared child"
  (let* ((child (fixture "pulseaudio"))
         (parent (fixture "klipperscreen" (list child)))
         (transformed '())
         (queries '())
         (policy
          (make-build-policy
           #:system "aarch64-linux"
           #:build-system "x86_64-linux"
           #:mixed-packages (list child)
           #:package-transform
           (lambda (p system)
             (set! transformed (cons (package-name p) transformed))
             (if (eq? p child)
                 (package (inherit p) (version "drifted"))
                 p)))))
    (parameterize ((available? (lambda (p candidate system)
                                (set! queries (cons (package-name p) queries))
                                ;; Only the cached parent is available.
                                (eq? p parent))))
      (let ((selected (build-policy-package policy parent)))
        (with-store store
          (and (string=?
                (derivation-file-name
                 (package-derivation store parent "aarch64-linux" #:graft? #f))
                (derivation-file-name
                 (package-derivation store selected "aarch64-linux" #:graft? #f)))
               (equal? (package-inputs selected) (package-inputs parent))
               (equal? queries '("klipperscreen"))
               (null? transformed)))))))

(test-assert "a parent miss still selects an available child natively"
  (let* ((child (fixture "native-child"))
         (parent (fixture "fallback-parent" (list child)))
         (policy (make-build-policy
                  #:system "aarch64-linux"
                  #:build-system "x86_64-linux"
                  #:mixed-packages (list child)
                  #:package-transform
                  (lambda (p system)
                    (if (eq? p child)
                        (package (inherit p) (version "drifted"))
                        p))))
         (queries '()))
    (parameterize ((available? (lambda (p candidate system)
                                (set! queries (cons (package-name p) queries))
                                (eq? p child))))
      (let ((selected (build-policy-package policy parent)))
        (with-store store
          (let* ((selected-drv
                  (package-derivation store selected "aarch64-linux" #:graft? #f))
                 (inputs (map derivation-input-path
                             (derivation-inputs selected-drv)))
                 (native (derivation-file-name
                          (package-derivation store child "aarch64-linux" #:graft? #f))))
            (and (member "native-child" queries)
                 (member native inputs))))))))

(test-end "policy-pulseaudio")
