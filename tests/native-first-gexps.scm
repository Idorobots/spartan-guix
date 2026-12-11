(use-modules (guix build-system)
             (guix build-system trivial)
             (guix derivations)
             (guix gexp)
             (guix packages)
             (guix store)
             (spartan packages mixed)
             (srfi srfi-1)
             (srfi srfi-64))

(define available? (@@ (spartan packages mixed) %native-outputs-available?))
(define (fixture name)
  (package
    (name name) (version "1") (source #f)
    (build-system trivial-build-system)
    (arguments (list #:builder #~(mkdir #$output)))
    (home-page "https://example.org") (synopsis "Gexp routing fixture")
    (description "Derivation-only native-first gexp routing fixture.") (license #f)))

;; Dependency membership alone cannot detect an expander dropping a suffix or
;; choosing the wrong output.  Inspect the exact values embedded in the builder.
(define (builder-expression drv)
  (call-with-input-file (last (derivation-builder-arguments drv)) read))

(define (contains-expression? value expression)
  (or (equal? value expression)
      (and (pair? expression)
           (or (contains-expression? value (car expression))
               (contains-expression? value (cdr expression))))))

;; Like GNU/TeX Live, retain SOURCE as a keyword argument and only turn it into
;; a gexp reference during the bag's build step, after the mapper has run.
(define source-argument-build-system
  (build-system
    (name 'source-argument)
    (description "File-like argument routing fixture")
    (lower
     (lambda* (name #:key source system #:allow-other-keys)
       (bag
         (name name) (system system)
         (arguments (list #:source source))
         (build
          (lambda* (name inputs #:key source system #:allow-other-keys)
            (gexp->derivation name #~(begin #$source (mkdir #$output))
                              #:system system #:graft? #f))))))))

(test-begin "native-first-gexps")

(with-store store
  (for-each
   (lambda (cross?)
     (for-each
      (lambda (child-hit?)
        (let* ((suffix (string-append (if cross? "cross" "native")
                                      (if child-hit? "-hit" "-miss")))
               (child (package (inherit (fixture (string-append "hidden-child-" suffix)))
                        (outputs '("out" "data"))))
               (fixed (package (inherit child)
                        (name (string-append "fixed-" (package-name child)))))
               (parent (package
                         (inherit (fixture (string-append "hidden-parent-" suffix)))
                         ;; Neither reference occurs in the declared input lists.
                         (arguments
                          (list #:builder
                                #~(begin #$(file-append child "/share" "/payload.patch")
                                         #+(file-append child "/bin" "/tool")
                                         #$(gexp-input
                                            (file-append child "/share" "/alternate.patch")
                                            "data")
                                         #$child
                                         #+child (mkdir #$output)))))))
          (parameterize ((available? (lambda (p candidate system)
                                       (and child-hit? (eq? p fixed)))))
            (call-with-values
                (lambda ()
                  (make-native-first-package-mapper
                   (lambda (p system) (if (eq? p child) fixed p))))
              (lambda (rewrite owns?)
                (let* ((selected (rewrite
                                  (if cross?
                                      (package-with-compilation-system
                                       parent #:system "x86_64-linux")
                                      parent)))
                       (drv (package-derivation store selected
                                                (if cross? "armhf-linux" "x86_64-linux")
                                                #:graft? #f))
                       (inputs (map derivation-input-path (derivation-inputs drv)))
                       (native (package-derivation store fixed
                                                   "x86_64-linux" #:graft? #f))
                       (runtime (if cross?
                                    (package-cross-derivation store fixed
                                                              "arm-linux-gnueabihf"
                                                              "x86_64-linux" #:graft? #f)
                                    native))
                       (expression (builder-expression drv)))
                  (test-assert (string-append suffix ": hidden runtime reference is routed")
                    (member (derivation-file-name runtime) inputs))
                  (test-assert (string-append suffix ": native reference uses its own context")
                    (member (derivation-file-name native) inputs))
                  (test-assert (string-append suffix ": runtime file-append retains every suffix")
                    (contains-expression?
                     (string-append (derivation->output-path runtime) "/share/payload.patch")
                     expression))
                  (test-assert (string-append suffix ": native file-append retains every suffix")
                    (contains-expression?
                     (string-append (derivation->output-path native) "/bin/tool")
                     expression))
                  (test-assert (string-append suffix ": an explicit output retains its suffix")
                    (contains-expression?
                     (string-append (derivation->output-path runtime "data")
                                    "/share/alternate.patch")
                     expression))
                  (test-assert (string-append suffix ": ordinary package references still expand")
                    (and (contains-expression? (derivation->output-path runtime) expression)
                         (contains-expression? (derivation->output-path native) expression)))))))))
      '(#f #t)))
   '(#f #t))

  (for-each
   (lambda (original-first?)
     (let* ((suffix (if original-first? "original-first" "fallback-first"))
            (child (fixture (string-append "cached-child-" suffix)))
            (fixed (package (inherit child)
                     (name (string-append "fixed-" (package-name child)))))
            (reference (file-append child "/payload"))
            (parent (package (inherit (fixture (string-append "cached-parent-" suffix)))
                      (arguments (list #:builder
                                       #~(begin #$reference (mkdir #$output))))))
            (upstream (with-store original-store
                        (package-derivation original-store parent "x86_64-linux" #:graft? #f))))
       (parameterize ((available? (const #f)))
         (call-with-values
             (lambda ()
               (make-native-first-package-mapper
                (lambda (p system) (if (eq? p child) fixed p))))
           (lambda (rewrite owns?)
             (when original-first?
               (package-derivation store parent "x86_64-linux" #:graft? #f))
             (let* ((selected (package-derivation store (rewrite parent) "x86_64-linux"
                                                  #:graft? #f))
                    (ordinary (package-derivation store parent "x86_64-linux" #:graft? #f))
                    (expected (package-derivation store fixed "x86_64-linux" #:graft? #f)))
               (test-assert (string-append suffix ": fallback ignores original lowering cache entries")
                 (member (derivation-file-name expected)
                         (map derivation-input-path (derivation-inputs selected))))
               (test-assert (string-append suffix ": cached references retain their suffix")
                 (contains-expression?
                  (string-append (derivation->output-path expected) "/payload")
                  (builder-expression selected)))
               (test-equal (string-append suffix ": original lowering ignores fallback cache entries")
                 (derivation-file-name upstream) (derivation-file-name ordinary))))))))
   '(#t #f))

  (test-assert "different fallback mappers do not share cached file-like lowering"
    (let* ((child (fixture "shared-policy-child"))
           (reference (file-append child "/payload"))
           (parent (package (inherit (fixture "shared-policy-parent"))
                     (arguments (list #:builder #~(begin #$reference (mkdir #$output)))))))
      (parameterize ((available? (const #f)))
        (every
         (lambda (name)
           (let ((fixed (package (inherit child) (name name))))
             (call-with-values
                 (lambda ()
                   (make-native-first-package-mapper
                    (lambda (p system) (if (eq? p child) fixed p))))
               (lambda (rewrite owns?)
                 (let ((selected (package-derivation store (rewrite parent) "x86_64-linux"
                                                    #:graft? #f))
                       (expected (package-derivation store fixed "x86_64-linux" #:graft? #f)))
                   (member (derivation-file-name expected)
                           (map derivation-input-path (derivation-inputs selected))))))))
         '("first-policy-child" "second-policy-child")))))

  (for-each
   (lambda (source-argument?)
     (test-assert (if source-argument?
                      "file-like source arguments route hidden packages despite a primed cache"
                      "computed source inputs route hidden packages despite a primed cache")
       (let* ((child (fixture "source-only-child"))
              (fixed (package (inherit child) (name "fixed-source-only-child")))
              (source (computed-file "source-only-reference"
                        #~(begin #$(file-append child "/payload") (mkdir #$output))))
              (parent (package (inherit (fixture "source-only-parent"))
                        (source source)
                        (build-system (if source-argument? source-argument-build-system
                                          trivial-build-system)))))
         (parameterize ((available? (const #f)))
           (package-derivation store parent "x86_64-linux" #:graft? #f)
           (call-with-values
               (lambda ()
                 (make-native-first-package-mapper
                  (lambda (p system) (if (eq? p child) fixed p))))
             (lambda (rewrite owns?)
               (let* ((selected (package-derivation store (rewrite parent) "x86_64-linux"
                                                    #:graft? #f))
                      (expected (derivation-file-name
                                 (package-derivation store fixed "x86_64-linux" #:graft? #f)))
                      (generated
                       (find (lambda (input)
                               (string-suffix? "-source-only-reference.drv"
                                               (derivation-input-path input)))
                             (derivation-inputs selected))))
                 (and generated
                      (contains-expression?
                       (string-append
                        (derivation->output-path (read-derivation-from-file expected))
                        "/payload")
                       (builder-expression (derivation-input-derivation generated)))
                      (member expected
                              (map derivation-input-path
                                   (derivation-inputs (derivation-input-derivation generated))))))))))))
   '(#f #t))

  (test-assert "a native hit inside a fallback gexp retains its entire hidden graph"
    (let* ((leaf (fixture "hidden-retained-leaf"))
           (middle (package (inherit (fixture "hidden-retained-middle"))
                     (arguments (list #:builder #~(begin #$leaf (mkdir #$output))))))
           (root (package (inherit (fixture "hidden-retained-root"))
                   (arguments (list #:builder #~(begin #$middle (mkdir #$output))))))
           (fixed '()))
      (parameterize ((available? (lambda (p candidate system) (eq? p middle))))
        (call-with-values
            (lambda ()
              (make-native-first-package-mapper
               (lambda (p system)
                 (set! fixed (cons p fixed))
                 (if (eq? p leaf)
                     (package (inherit p) (name "unexpectedly-rewritten-leaf")) p))))
          (lambda (rewrite owns?)
            (let* ((drv (package-derivation store (rewrite root) "x86_64-linux" #:graft? #f))
                   (upstream (with-store original-store
                               (package-derivation original-store middle "x86_64-linux"
                                                   #:graft? #f))))
              (and (not (memq leaf fixed))
                   (member (derivation-file-name upstream)
                           (map derivation-input-path (derivation-inputs drv)))))))))))

;; Like the pinned SCons lowerer, decline cross-compilation with #f instead
;; of returning a bag.  Neither dependency mapper may dereference that result.
(let* ((native-only
        (package (inherit (fixture "native-only-lowering"))
          (build-system
           (build-system
             (inherit trivial-build-system)
             (lower
              (lambda* (name #:key target #:allow-other-keys #:rest args)
                (and (not target)
                     (apply (build-system-lower trivial-build-system) name args))))))))
       (native-first
        (call-with-values
            (lambda () (make-native-first-package-mapper (lambda (p system) p)))
          (lambda (rewrite owns?) rewrite))))
  (for-each
   (lambda (rewrite label)
     (parameterize ((available? (const #f)))
       (let ((selected (rewrite native-only)))
         (test-assert (string-append label ": a native-only lowerer still works natively")
           (bag? (package->bag selected "armhf-linux" #f #:graft? #f)))
         (test-error (string-append label ": a declined cross lowering reports the Guix package error")
           package-cross-build-system-error?
           (package->bag selected "x86_64-linux" "arm-linux-gnueabihf" #:graft? #f)))))
   (list (make-compilation-package-mapper identity) native-first)
   '("compilation mapper" "native-first mapper")))

(with-store store
  (for-each
   (lambda (cross?)
     (let* ((child (package (inherit (fixture "reference-constraint-child"))
                     (outputs '("out" "data"))))
            (fixed (package (inherit child) (name "fixed-reference-constraint-child")))
            (references (list child (gexp-input child "data")
                              (gexp-input child "data" #:native? #t) "out"))
            (parent
             (package (inherit (fixture "reference-constraint-parent"))
               (build-system
                (build-system
                  (name 'reference-constraints)
                  (description "Native and cross reference constraint fixture")
                  (lower
                   (lambda* (name #:key system target #:allow-other-keys)
                     (bag (name name) (system system) (target target)
                       (arguments (list #:allowed-references references
                                        #:disallowed-references references))
                       (build
                        (lambda* (name #:optional inputs #:key system target
                                       allowed-references disallowed-references
                                       #:allow-other-keys)
                          (gexp->derivation name #~(mkdir #$output)
                                            #:system system #:target target #:graft? #f
                                            #:allowed-references allowed-references
                                            #:disallowed-references disallowed-references)))))))))))
       (parameterize ((available? (const #f)))
         (call-with-values
             (lambda () (make-native-first-package-mapper
                         (lambda (p system) (if (eq? p child) fixed p))))
           (lambda (rewrite owns?)
             (let* ((selected (rewrite parent))
                    (drv (if cross?
                             (package-cross-derivation store selected "aarch64-linux-gnu"
                                                       "x86_64-linux" #:graft? #f)
                             (package-derivation store selected "x86_64-linux" #:graft? #f)))
                    (native (package-derivation store fixed "x86_64-linux" #:graft? #f))
                    (runtime (if cross?
                                 (package-cross-derivation store fixed "aarch64-linux-gnu"
                                                           "x86_64-linux" #:graft? #f)
                                 native)))
               (for-each
                (lambda (key)
                  (test-assert (string-append (if cross? "cross: " "native: ") key
                                              " routes bare packages and retains native flags and outputs")
                    (let ((value (assoc-ref (derivation-builder-environment-vars drv) key)))
                      (every (lambda (path) (string-contains value path))
                             (list (derivation->output-path runtime)
                                   (derivation->output-path runtime "data")
                                   (derivation->output-path native "data"))))))
                '("allowedReferences" "disallowedReferences"))))))))
   '(#f #t)))

(define runner (test-runner-current))
(test-end "native-first-gexps")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
