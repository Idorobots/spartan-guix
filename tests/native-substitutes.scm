(use-modules (gnu packages base)
             (gnu packages guile)
             (guix build-system)
             (guix build-system trivial)
             (guix derivations)
             (guix gexp)
             (guix grafts)
             (guix monads)
             (guix packages)
             (guix profiles)
             (guix store)
             (guix utils)
             (spartan packages mixed)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "native-substitutes")

(define available? (@@ (spartan packages mixed) %native-outputs-available?))
(define outputs-available? (@@ (spartan packages mixed) native-outputs-available?))
(define candidate-usable? (@@ (spartan packages mixed) native-candidate-usable?))
(define* (fixture name #:optional (propagated '()))
  (package
    (name name) (version "1") (source #f)
    (build-system trivial-build-system)
    (arguments (list #:builder
                     #~(for-each (lambda (output) (mkdir (cdr output))) %outputs)))
    (outputs '("out" "debug"))
    (propagated-inputs propagated)
    (home-page "https://example.org") (synopsis "Substitute routing fixture")
    (description "A derivation-only fixture; no package builds are needed.")
    (license #f)))

(define (bag-for p) (package->bag p "aarch64-linux" #f #:graft? #f))

(with-store store
  (define base (fixture "native-substitute-outputs"))
  (define (drv p) (package-derivation store p "aarch64-linux" #:graft? #f))
  (define paths
    (map (lambda (output) (derivation-output-path (cdr output)))
         (derivation-outputs (drv base))))

  (define (collision-free? packages)
    (parameterize ((%current-system "aarch64-linux")
                   (%current-target-system #f) (%graft? #f))
      (run-with-store store
        (check-for-collisions (packages->manifest packages) "aarch64-linux"))))

  (test-assert "query all exact native outputs together, including debug"
    (let ((seen #f))
      (and (outputs-available? store base "aarch64-linux"
                              #:valid? (const #f)
                              #:substitutes (lambda (store paths) (set! seen paths) paths))
           (lset= string=? seen paths)
           (= 2 (length seen)))))

  (test-assert "a missing debug substitute keeps the cross fallback eligible"
    (not (outputs-available?
          store base "aarch64-linux" #:valid? (const #f)
          #:substitutes (lambda (store paths)
                          (remove (lambda (path) (string-suffix? "-debug" path)) paths)))))

  (test-assert "local outputs skip substitute queries"
    (outputs-available? store base "aarch64-linux" #:valid? (const #t)
                        #:substitutes (lambda args (error "unexpected query"))))

  (test-assert "local and remote outputs can satisfy the same package"
    (let ((seen #f) (local (car paths)))
      (and (outputs-available? store base "aarch64-linux"
                              #:valid? (lambda (store path) (string=? local path))
                              #:substitutes (lambda (store paths) (set! seen paths) paths))
           (= 1 (length seen)) (not (member local seen)))))

  (test-assert "substitution-disabled recipes accept only local outputs"
    (let ((p (package (inherit hello)
                      (arguments (list #:substitutable? #f)))))
      (and (not (outputs-available? store p "aarch64-linux" #:valid? (const #f)
                                    #:substitutes (lambda args (error "unexpected query"))))
           (outputs-available? store p "aarch64-linux" #:valid? (const #t)
                               #:substitutes (lambda args (error "unexpected query"))))))

  (test-error "query failures propagate instead of being recorded as misses"
    #t
    (outputs-available? store base "aarch64-linux" #:valid? (const #f)
                         #:substitutes (lambda args (error "query failed"))))

  (define* (batch-checks proc #:key (valid? (const #f))
                         (substitutes (lambda (store paths) paths))
                         (batch-size 256))
    (call-with-values
        (lambda ()
          (make-native-output-checker #:valid? valid?
                                      #:substitutes substitutes #:batch-size batch-size))
      proc))
  (define (output-paths p system)
    (map (lambda (output) (derivation-output-path (cdr output)))
         (derivation-outputs (package-derivation store p system #:graft? #f))))

  (test-assert "registered roots are lazy and query distinct outputs in one batch"
    (let ((queries '()) (a (fixture "batch-root-a")) (b (fixture "batch-root-b")))
      (batch-checks
       (lambda (check register)
         (register (list a b a (package (inherit b))) "aarch64-linux")
         (and (null? queries)
              (check a a "aarch64-linux")
              (check b b "aarch64-linux")
              (= 1 (length queries))
              (lset= string=? (car queries)
                     (append (output-paths a "aarch64-linux")
                             (output-paths b "aarch64-linux")))))
       #:substitutes (lambda (store paths) (set! queries (cons paths queries)) paths))))

  (test-assert "batched partial hits and misses are cached without hiding a missing debug output"
    (let ((queries 0) (a (fixture "batch-hit")) (b (fixture "batch-miss")))
      (batch-checks
       (lambda (check register)
         (register (list a b) "aarch64-linux")
         (and (check a a "aarch64-linux")
              (not (check b b "aarch64-linux"))
              (not (check (package (inherit b)) b "aarch64-linux"))
              (= 1 queries)))
       #:substitutes (lambda (store paths)
                       (set! queries (+ 1 queries))
                       (remove (lambda (path) (string-suffix? "-batch-miss-1-debug" path))
                               paths)))))

  (test-assert "large frontiers use bounded batches and reuse their results"
    (let ((queries '())
          (packages (map (lambda (n) (fixture (string-append "batch-sized-" (number->string n))))
                         (iota 5))))
      (batch-checks
       (lambda (check register)
         (register packages "aarch64-linux")
         (and (every (lambda (p) (check p p "aarch64-linux")) packages)
              (equal? '(3 3 3 1) (reverse (map length queries)))))
       #:batch-size 3
       #:substitutes (lambda (store paths) (set! queries (cons paths queries)) paths))))

  (test-assert "batched lookup omits local and substitution-disabled outputs"
    (let* ((a (fixture "batch-local"))
           (b (package (inherit hello) (name "batch-no-substitutes")
                (arguments (list #:substitutable? #f))))
           (local (car (output-paths a "aarch64-linux")))
           (queries '()))
      (batch-checks
       (lambda (check register)
         (register (list a b) "aarch64-linux")
         (and (check a a "aarch64-linux")
              (not (check b b "aarch64-linux"))
              (= 1 (length queries))
              (equal? (car queries)
                      (remove (lambda (path) (string=? local path))
                              (output-paths a "aarch64-linux")))))
       #:valid? (lambda (store path) (string=? path local))
       #:substitutes (lambda (store paths) (set! queries (cons paths queries)) paths))))

  (test-assert "a failed batch propagates and can be retried without cached false misses"
    (let ((queries 0) (p (fixture "batch-retry")))
      (batch-checks
       (lambda (check register)
         (register (list p) "aarch64-linux")
         (and (catch 'batch-query-failed
                (lambda () (check p p "aarch64-linux") #f)
                (lambda args #t))
              (check p p "aarch64-linux")
              (= 2 queries)))
       #:substitutes (lambda (store paths)
                       (set! queries (+ 1 queries))
                       (if (= 1 queries) (throw 'batch-query-failed) paths)))))

  (test-assert "native frontiers are separated by output architecture"
    (let ((queries '()) (a (fixture "batch-armhf")) (b (fixture "batch-aarch64")))
      (batch-checks
       (lambda (check register)
         (register (list a) "arm-linux-gnueabihf")
         (register (list b) "aarch64-linux")
         (and (check a a "armhf-linux")
              (= 1 (length queries))
              (lset= string=? (car queries) (output-paths a "armhf-linux"))
              (check b b "aarch64-linux")
              (= 2 (length queries))
              (lset= string=? (car queries) (output-paths b "aarch64-linux"))))
       #:substitutes (lambda (store paths) (set! queries (cons paths queries)) paths))))

  (test-assert "batched native hits query upstream output paths before transforming"
    (let* ((p (fixture "batch-transform"))
           (queries '()) (transforms 0))
      (batch-checks
       (lambda (check register)
         (register (list p) "aarch64-linux")
         (call-with-values
             (lambda ()
               (make-native-first-package-mapper
                (lambda (p system) (set! transforms (+ transforms 1)) p)
                #:native-output-check check))
           (lambda (rewrite owns?)
             (and (string=? (derivation-file-name (drv p))
                            (derivation-file-name (drv (rewrite p))))
                  (zero? transforms)
                  (= 1 (length queries))
                  (lset= string=? (car queries) (output-paths p "aarch64-linux"))))))
       #:substitutes (lambda (store paths) (set! queries (cons paths queries)) paths))))

  (test-assert "batching a native hit never transforms its fallback-only dependencies"
    (let* ((child (fixture "batch-native-child"))
           (p (package (inherit (fixture "batch-native-parent")) (inputs (list child)))))
      (batch-checks
       (lambda (check register)
         (register (list p) "aarch64-linux")
         (let ((selected (package-with-compilation-system
                          p #:system "x86_64-linux" #:native-output-check check
                          #:fallback (lambda (p) (error "unexpected fallback")))))
           (string=? (derivation-file-name (drv p))
                     (derivation-file-name (drv selected)))))
       #:substitutes (lambda (store paths) paths))))

  (test-assert "a fallback queues sibling native checks together"
    (let* ((a (fixture "batch-sibling-a")) (b (fixture "batch-sibling-b"))
           (p (package (inherit (fixture "batch-fallback-parent")) (inputs (list a b))))
           (queries '()))
      (batch-checks
       (lambda (check register)
         (call-with-values
             (lambda () (make-native-first-package-mapper
                         (lambda (p system) p) #:native-output-check check))
           (lambda (rewrite owns?)
             (drv (rewrite p))
             (any (lambda (batch)
                    (every (lambda (path) (member path batch))
                           (append (output-paths a "aarch64-linux")
                                   (output-paths b "aarch64-linux"))))
                  queries))))
       #:substitutes (lambda (store paths)
                       (set! queries (cons paths queries))
                       (remove (lambda (path) (string-contains path "-batch-fallback-parent-"))
                               paths)))))

  (test-assert "selection is lazy, memoized and native on a hit, with exact original outputs"
    (let ((queries 0) (p (fixture "native-substitute-hit")))
      (parameterize ((available? (lambda (p candidate system) (set! queries (+ 1 queries)) #t)))
        (let ((selected (package-with-compilation-system p #:system "x86_64-linux")))
          (and (zero? queries)
               (string=? "aarch64-linux" (bag-system (bag-for selected)))
               (not (bag-target (bag-for selected)))
               (= 1 queries)
               (string=? (derivation-file-name (drv p))
                         (derivation-file-name (drv selected)))
               (= 1 queries))))))

  (test-assert "a miss uses the existing direct cross derivation without copies"
    (let ((p (fixture "native-substitute-miss")))
      (parameterize ((available? (const #f)))
        (let ((selected (package-with-compilation-system p #:system "x86_64-linux")))
          (and (string=? "x86_64-linux" (bag-system (bag-for selected)))
               (string=? "aarch64-linux-gnu" (bag-target (bag-for selected)))
               (string=? (derivation-file-name (drv selected))
                         (derivation-file-name
                          (package-cross-derivation store p "aarch64-linux-gnu"
                                                    "x86_64-linux" #:graft? #f))))))))

  (test-assert "the exact upstream recipe reaches the availability check"
    (let* ((library (fixture "native-original-library"))
           (base (fixture "native-original-consumer" (list library)))
           (checked #f))
      (parameterize ((available? (lambda (p candidate system)
                                   (when (eq? p base)
                                     (set! checked candidate))
                                   #f)))
        (let ((selected (package-with-compilation-system base #:system "x86_64-linux")))
          (bag-for selected)
          (and (eq? base checked)
               (string=? "x86_64-linux" (bag-system (bag-for selected))))))))

  (test-assert "a native hit keeps nested propagated inputs native inside a cross consumer"
    (let* ((leaf (fixture "cached-native-propagated-leaf"))
           (library (fixture "cached-native-propagated-library" (list leaf)))
           (consumer (fixture "missing-cross-propagated-consumer" (list library)))
           (queries '()))
      (parameterize ((available? (lambda (p candidate system)
                                  (set! queries (cons p queries))
                                  (eq? p library))))
        (let* ((selected (package-with-compilation-system consumer #:system "x86_64-linux"))
               (inputs (map derivation-input-path (derivation-inputs (drv selected))))
               (native-leaf (derivation-file-name (drv leaf)))
               (cross-leaf (derivation-file-name
                            (package-cross-derivation store leaf "aarch64-linux-gnu"
                                                      "x86_64-linux" #:graft? #f))))
          (and (memq library queries)
               (not (memq leaf queries))
               (member native-leaf inputs)
               (not (member cross-leaf inputs)))))))

  (test-assert "native substitutes are rejected when propagated library paths differ"
    (let* ((library (fixture "native-compatibility-library"))
           (base (fixture "native-compatibility-consumer" (list library)))
           (candidate (package
                        (inherit base)
                        (propagated-inputs
                         (list (package-with-compilation-system
                                library #:system "x86_64-linux"))))))
      (parameterize ((available? (const #f)))
        (and (not (candidate-usable? store base candidate "aarch64-linux"
                                    #:valid? (const #t)))
             (candidate-usable? store base base "aarch64-linux" #:valid? (const #t))))))

  (test-assert "native build tools and same-platform requests do not query substitutes"
    (let ((p (fixture "native-substitute-tool")))
      (parameterize ((available? (lambda args (error "unexpected query"))))
        (let ((tool (package->bag
                     (package-with-compilation-system p #:system "x86_64-linux")
                     "x86_64-linux" #f))
              (native (bag-for
                       (package-with-compilation-system p #:system "aarch64-linux"))))
          (and (string=? "x86_64-linux" (bag-system tool)) (not (bag-target tool))
               (string=? "aarch64-linux" (bag-system native)) (not (bag-target native)))))))

  (for-each
   (lambda (native-library?)
     (test-assert (if native-library?
                      "native and cross consumers share native propagated libraries in bags and profiles"
                      "native and cross consumers share cross propagated libraries in bags and profiles")
       (let* ((suffix (if native-library? "native" "cross"))
              (library (fixture (string-append "shared-library-" suffix)))
              (native (fixture (string-append "native-consumer-" suffix) (list library)))
              (cross (fixture (string-append "cross-consumer-" suffix) (list library))))
         (parameterize ((available?
                         (lambda (p candidate system)
                           (cond ((string-prefix? "native-consumer" (package-name p))
                                  native-library?)
                                 ((string-prefix? "cross-consumer" (package-name p)) #f)
                                 (else native-library?)))))
           (let* ((native (package-with-compilation-system native #:system "x86_64-linux"))
                  (cross (package-with-compilation-system cross #:system "x86_64-linux"))
                  (lib (package-with-compilation-system library #:system "x86_64-linux"))
                  (lib-drv (drv lib)))
             (and (string=? (if native-library? "aarch64-linux" "x86_64-linux")
                            (bag-system (bag-for native)))
                  (string=? "x86_64-linux" (bag-system (bag-for cross)))
                  (every (lambda (p)
                           (member (derivation-file-name lib-drv)
                                   (map derivation-input-path (derivation-inputs (drv p)))))
                         (list native cross))
                  (collision-free? (list native cross))))))))
   '(#t #f))

  (for-each
   (lambda (choices)
     (test-assert (string-append "Guile/Readline profiles stay coherent with native choices "
                                 (object->string choices))
       ;; A fresh recipe transformation gives each case independent package
       ;; identities; library choices remain shared, just as in one invocation.
       (let* ((rewrite (make-mixed-compilation-rewriter
                        #:system "x86_64-linux"
                        #:consumers (list guile-3.0 guile-3.0-latest guile-readline)
                        #:package-transform (lambda (p system) (package (inherit p)))))
              (bases (list guile-3.0 guile-3.0-latest guile-readline)))
         (parameterize ((available?
                         (lambda (p candidate system)
                           (cond ((string=? "guile" (package-name p))
                                  (if (string=? (package-version p) (package-version guile-3.0))
                                      (car choices) (cadr choices)))
                                 ((string=? "guile-readline" (package-name p)) (caddr choices))
                                 (else #t)))))
           (let ((selected (map rewrite bases)))
             (and (every (lambda (p native?)
                           (string=? (if native? "aarch64-linux" "x86_64-linux")
                                     (bag-system (bag-for p))))
                         selected choices)
                  ;; Separate profiles: two Guile versions themselves cannot
                  ;; coexist as direct entries, regardless of compilation mode.
                  (collision-free? (list (car selected) (caddr selected)))
                  (collision-free? (list (cadr selected) (caddr selected)))))))))
   '((#t #f #t) (#f #t #f) (#f #f #t) (#t #t #f))))

(define runner (test-runner-current))
(test-end "native-substitutes")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
