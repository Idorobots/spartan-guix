(define-module (spartan packages guile)
  #:use-module ((gnu packages admin) #:select (shepherd-0.10 shepherd-1.0))
  #:use-module (gnu packages guile)
  #:use-module ((gnu packages ssh) #:select (guile-ssh))
  #:use-module ((guix config) #:select (%system))
  #:use-module (guix memoization)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (ice-9 match)
  #:use-module (spartan packages mixed)
  #:export (make-mixed-compilation-rewriter))

(define %selective-consumers
  (list shepherd-0.10 shepherd-1.0 guile-ssh guile-readline))

(define make-mixed-compilation-rewriter
  (memoize
   (lambda* (#:key (replacements '()) (system %system)
                  (runtime-system "aarch64-linux")
                  (package-transform (lambda (p system) p))
                  (guiles (list guile-3.0 guile-3.0-latest))
                  (consumers %selective-consumers))
     "Return a mixed-compilation rewriter for RUNTIME-SYSTEM packages.
Compile selected packages on SYSTEM when their native outputs are unavailable.
Apply PACKAGE-TRANSFORM to native candidates and cross recipes for selected
GUILES and CONSUMERS.  It takes a package and its output system.  Apply
REPLACEMENTS as recipe variants, rewriting their runtime dependencies too.
No hardware or SDK fixes are enabled by default.  Native inputs selected as
CONSUMERS are adapted as well; unrelated build-only tools remain upstream.
CONSUMERS selects the packages to adapt, after recipe rewriting."
     (let ((system (gnu-triplet->nix-system system))
           (runtime-system (gnu-triplet->nix-system runtime-system)))
       (define routed-guiles
         (map (lambda (base)
                (cons base
                      (package-with-compilation-system
                       base #:system system #:package-transform package-transform)))
              guiles))

       (define (rewrite-input input)
         (match input
           ((label (? package? p) outputs ...)
            (let ((selected (rewrite p)))
              (if (eq? selected p) input (cons* label selected outputs))))
           (_ input)))

       (define (rewrite-native-input input)
         ;; Native inputs precede runtime inputs in PATH/PKG_CONFIG_PATH.
         ;; Align direct Guile duplicates and adapt selected native build tools
         ;; without descending into unrelated build-only tools.
         (match input
           ((label (? package? p) outputs ...)
            (let ((selected (or (assq-ref routed-guiles p)
                                (and (memq p consumers)
                                     (rewrite p)))))
              (if selected (cons* label selected outputs) input)))
           (_ input)))

       (define rewrite
         (mlambdaq (p)
           ;; Adapt only after recipe rewriting: the adapter delegates to the
           ;; underlying recipe and re-evaluates it in the build context.
           (let ((selected (rewrite-package p)))
             (if (memq p consumers)
                  (package-with-compilation-system selected #:system system
                                                   #:package-transform package-transform)
                 selected))))

       (define (rewrite-package p)
         (or (assq-ref routed-guiles p)
             (let* ((p (or (assq-ref replacements p) p))
                    (original-inputs (package-inputs p))
                    (propagated (package-propagated-inputs p))
                    (original-replacement (package-replacement p)))
               (if (and (equal? original-inputs (map rewrite-input original-inputs))
                        (equal? propagated (map rewrite-input propagated))
                        (eq? original-replacement
                             (and original-replacement (rewrite original-replacement))))
                   p
                   (package
                     (inherit p)
                     (location (package-location p))
                     ;; Keep fields deferred: the eventual native/cross context
                     ;; can select different upstream inputs and arguments.
                     (inputs (map rewrite-input (package-inputs p)))
                     (native-inputs
                      (if (%current-target-system)
                          (package-native-inputs p)
                          (map rewrite-native-input (package-native-inputs p))))
                     (propagated-inputs
                      (map rewrite-input (package-propagated-inputs p)))
                     (replacement
                      (and=> (package-replacement p) rewrite)))))))

       (lambda (package)
         ;; Inspect the intended runtime graph even on an x86 image runner.
         ;; Input selection in the resulting recipes remains deferred.
         (parameterize ((%current-system runtime-system)
                        (%current-target-system #f))
           (rewrite package)))))))
