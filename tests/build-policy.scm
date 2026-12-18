(use-modules (gnu)
             (gnu bootloader grub)
             (gnu image)
             (gnu packages base)
             (gnu packages guile)
             (gnu packages pdf)
             (gnu packages flashing-tools)
             (gnu packages virtualization)
             (gnu system image)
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
             (spartan packages build-fixes)
             (spartan packages mixed)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-9)
             (srfi srfi-64))

(define available? (@@ (spartan packages mixed) %native-outputs-available?))
(available? (const #f))
(use-modules (gnu system images raspberrypi)
             (gnu system images pinephone))

(test-begin "build-policy")

(define* (fixture name #:optional (inputs '()))
  (package
    (name name) (version "1") (source #f)
    (build-system trivial-build-system)
    (inputs inputs)
    (arguments (list #:builder #~(mkdir #$output)))
    (home-page "https://example.org") (synopsis "Policy fixture")
    (description "Derivation-only build-policy fixture.") (license #f)))

;; Model graft analysis yielding to Guix's build accumulator.  The handler below
;; resumes the request without executing it; this compiler needs no build output.
(define-record-type <build-pause>
  (build-pause package inspect) build-pause?
  (package build-pause-package) (inspect build-pause-inspect))
(define-gexp-compiler build-pause-compiler <build-pause>
  compiler =>
  (lambda (pause system target)
    (lambda (store)
      (let ((drv (package-derivation store (build-pause-package pause) system #:graft? #f))
            (policy (%active-build-policy))
            (mapper ((@@ (spartan packages mixed) %active-package-mapper))))
        (build-things store (list (derivation-file-name drv)))
        ((build-pause-inspect pause)
         (and (eq? policy (%active-build-policy))
              (eq? mapper ((@@ (spartan packages mixed) %active-package-mapper)))))
        (values "resumed" store))))
  expander => (@@ (guix gexp) default-expander))

(with-store store
  (define (drv p system)
    (package-derivation store p system #:graft? #f))
  (define (lower p system)
    (parameterize ((%graft? #f))
      (run-with-store store (lower-object p system #:target #f))))

  (test-assert "transformation properties survive inheritance and composition without changing output paths"
    (let* ((base (fixture "inherited-transform-state"))
           (child (fixture "inherited-transform-child"))
           (wrap make-idempotent-package-transform)
           (append-version
            (lambda (suffix)
              (lambda (p system)
                (package (inherit p)
                  (version (string-append (package-version p) suffix))
                  ;; A callback may replace properties; the policy retains the
                  ;; other stage's history as well as this user property.
                  (properties '((fixture . #t)))))))
           (force (wrap (append-version "+forced")))
           (ordinary (wrap (append-version "+ordinary"))))
      (parameterize ((%current-system "x86_64-linux") (%current-target-system #f))
        (let* ((fixed (ordinary (force base "x86_64-linux") "x86_64-linux"))
               (copy (package (inherit fixed) (inputs (list child))))
               (selected (ordinary (force copy "x86_64-linux") "x86_64-linux"))
               (expected (package (inherit base) (version "1+forced+ordinary")
                           (inputs (list child)))))
          (and (eq? selected copy)
               (assq-ref (package-properties selected) 'fixture)
               (string=? (derivation-file-name (drv expected "x86_64-linux"))
                         (derivation-file-name (drv selected "x86_64-linux"))))))))

  (test-assert "transformation wrappers isolate native, cross, and independent policy stages"
    (let* ((base (fixture "transform-context-state"))
           (calls 0)
           (raw (lambda (p system)
                  (set! calls (+ calls 1))
                  (package (inherit p)
                    (version (string-append (package-version p)
                                            (if (%current-target-system) "+cross" "+native"))))))
           (wrap make-idempotent-package-transform)
           (first (wrap raw)) (second (wrap raw)))
      (parameterize ((%current-system "aarch64-linux") (%current-target-system #f))
        (let ((native (first base "aarch64-linux")))
          (and (eq? native (first base "aarch64-linux"))
               (eq? native (first native "aarch64-linux"))
               (= calls 1)
               (string=? "1+native+native" (package-version (second native "aarch64-linux")))
               (parameterize ((%current-system "x86_64-linux")
                              (%current-target-system "aarch64-linux-gnu"))
                 (string=? "1+cross" (package-version (first base "aarch64-linux"))))
               (eq? native (first base "aarch64-linux"))
               (= calls 3))))))

  ;; No callback-side guard: a second application changes the derivation.  Test
  ;; all policy factories and a routed propagated input, not just callback counts.
  (for-each
   (lambda (make-policy label)
     (for-each
      (lambda (hit?)
        (test-assert (string-append label ": a mixed " (if hit? "hit skips" "miss applies once")
                                    " an unguarded transform")
          (let* ((child (fixture (string-append label "-once-child")))
                 (base (package (inherit (fixture (string-append label "-once")))
                         (propagated-inputs (list child))))
                 (calls '())
                 (transform
                  (lambda (p system)
                    (if (string=? (package-name p) (package-name base))
                        (begin
                          (set! calls (cons (list (package-version p) (%current-system)
                                                 (%current-target-system)) calls))
                          (package (inherit p)
                            (version (string-append (package-version p) "+fix"))))
                        p)))
                 (policy (make-policy #:mixed-packages (list base)
                                      #:package-transform transform)))
            (parameterize ((available? (const hit?)))
              (let* ((selected (drv (build-policy-package policy base) "aarch64-linux"))
                     (expected (if hit? (drv base "aarch64-linux")
                                   (package-cross-derivation
                                    store (transform base "aarch64-linux")
                                    "aarch64-linux-gnu" "x86_64-linux" #:graft? #f))))
                (and (if hit? (null? calls) (every (lambda (v) (string=? (car v) "1")) calls))
                     (string=? (derivation-file-name expected)
                               (derivation-file-name selected))))))))
      '(#t #f)))
   (list (lambda* (#:key mixed-packages package-transform)
           (make-build-policy #:system "aarch64-linux" #:build-system "x86_64-linux"
                              #:mixed-packages mixed-packages #:package-transform package-transform))
         (lambda* (#:key mixed-packages package-transform)
            (make-raspberry-pi-aarch64-build-policy
            #:build-system "x86_64-linux" #:mixed-packages mixed-packages
            #:package-transform package-transform))
         (lambda* (#:key mixed-packages package-transform)
           (make-pinephone-build-policy
            #:build-system "x86_64-linux" #:mixed-packages mixed-packages
            #:package-transform package-transform)))
   '("generic" "raspberry-pi" "pinephone"))

  ;; A mixed root can be reached as a native output request (deployment helpers)
  ;; or through a cross consumer.  Available native propagated libraries must
  ;; keep the same paths in both cases, regardless of which request comes first.
  (for-each
   (lambda (system target)
     (for-each
      (lambda (cross-first?)
        (parameterize ((%current-system system) (%current-target-system #f))
          (let* ((child (fixture "mixed-request-library"))
                 (base (package (inherit (fixture "mixed-request-consumer"))
                         (propagated-inputs (list child))))
                 (policy (make-build-policy #:system system #:build-system "x86_64-linux"
                                            #:mixed-packages (list base))))
            (parameterize ((available? (lambda (p candidate system) (eq? p child))))
              (let* ((selected (build-policy-package policy base))
                     (native (lambda () (derivation-file-name (lower selected system))))
                     (cross (lambda ()
                              (parameterize ((%graft? #f))
                                (derivation-file-name
                                 (run-with-store store
                                   (lower-object selected "x86_64-linux" #:target target))))))
                     (first ((if cross-first? cross native)))
                     (second ((if cross-first? native cross))))
                (test-equal (string-append system ": mixed native and cross requests share a derivation, "
                                           (if cross-first? "cross first" "native first"))
                  first second))))))
      '(#f #t)))
   '("armhf-linux" "aarch64-linux")
   '("arm-linux-gnueabihf" "aarch64-linux-gnu"))

  (test-assert "unguarded forced and ordinary transforms survive internal copies without stacking"
    (let* ((base (fixture "composed-once"))
           (append-version
            (lambda (suffix)
              (lambda (p system)
                (if (string=? (package-name p) (package-name base))
                    (package (inherit p) (version (string-append (package-version p) suffix)))
                    p))))
           (force (append-version "+forced"))
           (transform (append-version "+ordinary"))
           (policy (make-build-policy
                    #:system "aarch64-linux" #:build-system "x86_64-linux"
                    #:mixed-packages (list base)
                    #:forced-package-transform force #:package-transform transform))
           (selected (drv (build-policy-package policy base) "aarch64-linux"))
           (expected (package-cross-derivation
                      store (transform (force base "aarch64-linux") "aarch64-linux")
                      "aarch64-linux-gnu" "x86_64-linux" #:graft? #f)))
      (string=? (derivation-file-name expected) (derivation-file-name selected))))

  (test-assert "a generic policy has no implicit Guile mixed root or board fixes"
    (let* ((policy (make-build-policy #:system "armhf-linux"))
           (bag (package->bag (build-policy-package policy guile-3.0)
                             "armhf-linux" #f #:graft? #f)))
        (and (string=? "armhf-linux" (bag-system bag)) (not (bag-target bag)))))

  (for-each
   (lambda (compatible?)
     (test-assert
         (if compatible? "native candidate comparison ignores an enclosing OS policy"
                         "native output lookup ignores an enclosing OS policy")
       (let* ((tool (fixture "native-query-tool"))
              (base (package (inherit (fixture "native-query-consumer"))
                      (arguments (list #:builder
                                       #~(begin #$(file-append tool "/tool")
                                                (mkdir #$output))))))
              (paths (map (lambda (entry) (derivation-output-path (cdr entry)))
                          (derivation-outputs (drv base "aarch64-linux"))))
              (policy
               (make-build-policy
                #:system "aarch64-linux"
                #:forced-package-transform
                (lambda (p system)
                  (if (eq? p tool) (package (inherit p) (version "forced")) p)))))
         ;; A builder-only dependency models the kernel's native build tools.
         ;; Only the canonical parent's outputs are available.  The surrounding
         ;; policy would change its hash by forcing TOOL during the lookup.
         (parameterize ((%active-build-policy policy) (available? (const #t)))
           (with-store query-store
             (let ((valid? (lambda (store path) (member path paths)))
                   (substitutes (lambda (store paths) '())))
               (if compatible?
                   ((@@ (spartan packages mixed) native-candidate-usable?)
                    query-store base base "aarch64-linux"
                    #:valid? valid? #:substitutes substitutes)
                   (native-outputs-available? query-store base "aarch64-linux"
                                              #:valid? valid? #:substitutes substitutes))))))))
   '(#f #t))

  (test-assert "direct native-hit derivation lowering preserves its builder dependencies"
    (let* ((tool (fixture "direct-native-tool"))
           (base (package (inherit (fixture "direct-native-consumer"))
                   (arguments (list #:builder #~(begin #$tool (mkdir #$output))))))
           (upstream (drv base "aarch64-linux"))
           (policy
            (make-build-policy
             #:system "aarch64-linux" #:mixed-packages (list base)
             #:forced-package-transform
             (lambda (p system)
               (if (eq? p tool) (package (inherit p) (version "forced")) p)))))
      (parameterize ((%active-build-policy policy)
                     (available? (lambda (p candidate system) (eq? p base))))
        (with-store selected-store
          (string=? (derivation-file-name upstream)
                    (derivation-file-name
                     (package-derivation selected-store (build-policy-package policy base)
                                         "aarch64-linux" #:graft? #f)))))))

  (for-each
   (lambda (hit?)
     (test-assert
         (string-append "forced transforms preserve distinct same-name bootstrap recipes on a "
                        (if hit? "hit" "miss"))
       ;; Model bootstrap Guile -> bootstrap pkg-config -> final Guile.  The
       ;; bootstrap and final tools deliberately share a name and version.
       ;; Neither variant is hidden: correctness must follow from transforming
       ;; each recipe, not from special-casing bootstrap package properties.
       (let* ((bootstrap (fixture "forced-bootstrap-tool"))
              (intermediate (fixture "forced-bootstrap-consumer" (list bootstrap)))
              (base (package (inherit bootstrap) (inputs (list intermediate))))
              (transform
               (lambda (p system)
                 (if (not (string=? (package-name p) "forced-bootstrap-tool"))
                     p
                     (package (inherit p)
                       (version (string-append (package-version p) "+forced"))
                       (arguments (list #:builder #~(begin (mkdir #$output)
                                                          (display "fixed"))))))))
              (policy (make-build-policy #:system "aarch64-linux"
                                         #:forced-package-transform transform)))
         (parameterize ((available? (const hit?)))
           (let* ((selected (build-policy-package policy bootstrap))
                  (bag (package->bag selected "aarch64-linux" #f #:graft? #f)))
             ;; Check before deriving: a regression must fail immediately rather
             ;; than enter the cycle and consume unbounded memory in this test.
             (and (not (assoc "forced-bootstrap-consumer" (bag-build-inputs bag)))
                  (string=? (derivation-file-name (drv (transform bootstrap "aarch64-linux")
                                                       "aarch64-linux"))
                            (derivation-file-name (drv selected "aarch64-linux")))
                  (not (string=?
                        (derivation-file-name (drv bootstrap "aarch64-linux"))
                        (derivation-file-name
                         (drv (build-policy-package policy base) "aarch64-linux"))))))))))
   '(#t #f))

  (for-each
   (lambda (hit?)
     (test-assert
         (if hit? "a forced transform precedes a mixed root's substitute check"
                  "a mixed miss applies the ordinary transform after the forced transform")
       (let* ((base (fixture "forced-selection-order"))
              (queries '()) (ordinary-calls '())
              (force-package
               (lambda (p system)
                 (if (and (string=? (package-name p) (package-name base))
                          (string=? (package-version p) "1"))
                     (package (inherit p) (version "forced")) p)))
              (policy
               (make-build-policy
                #:system "aarch64-linux" #:build-system "x86_64-linux"
                #:mixed-packages (list base)
                #:forced-package-transform force-package
                #:package-transform
                (lambda (p system)
                  (if (string=? (package-name p) (package-name base))
                      (begin
                        (set! ordinary-calls (cons (package-version p) ordinary-calls))
                        (if (string=? (package-version p) "forced")
                            (package (inherit p) (version "fallback")) p))
                      p)))))
         (parameterize ((available? (lambda (p candidate system)
                                     (when (string=? (package-name p) (package-name base))
                                       (set! queries (cons (package-version p) queries)))
                                     hit?)))
           (let* ((selected (drv (build-policy-package policy base) "aarch64-linux"))
                  (expected (package (inherit base) (version (if hit? "forced" "fallback"))))
                  (expected (if hit? (drv expected "aarch64-linux")
                                (package-cross-derivation store expected "aarch64-linux-gnu"
                                                          "x86_64-linux" #:graft? #f))))
             (and (pair? queries) (string=? "forced" (last queries))
                  (not (member "1" queries))
                  (if hit? (null? ordinary-calls)
                      (and (pair? ordinary-calls)
                           (string=? "forced" (last ordinary-calls))))
                  (string=? (derivation-file-name expected) (derivation-file-name selected))))))))
   '(#t #f))

  (test-assert "one mixed adapter forces target recipes and preserves build-machine recipes"
    (let* ((base (fixture "forced-target-scope"))
           (policy
            (make-build-policy
             #:system "aarch64-linux" #:build-system "x86_64-linux"
             #:mixed-packages (list base)
             #:forced-package-transform
             (lambda (p system)
               (if (and (string=? (package-name p) (package-name base))
                        (string=? (package-version p) "1"))
                   (package (inherit p) (version "forced")) p))))
           (selected (build-policy-package policy base)))
      (and (string=? "forced-target-scope-1"
                     (bag-name (package->bag selected "x86_64-linux" #f #:graft? #f)))
           (string=? "forced-target-scope-forced"
                     (bag-name (package->bag selected "x86_64-linux" "aarch64-linux-gnu"
                                             #:graft? #f)))
           (string=? "forced-target-scope-forced"
                     (bag-name (package->bag selected "aarch64-linux" #f #:graft? #f)))
           (string=? "forced-target-scope-1"
                     (bag-name (package->bag selected "x86_64-linux" #f #:graft? #f))))))

  (test-assert "OS policy preserves split package outputs in profiles and image conversion"
    (let* ((base (package (inherit (fixture "split-profile-output"))
                   (outputs '("out" "bin"))))
           (policy (make-build-policy #:system "armhf-linux"))
           (os (with-build-policy
                (operating-system (inherit rpi2-barebones-os)
                  (kernel base) (firmware '())
                  (packages (list (list base "bin"))) (services '()))
                policy)))
      (every
       (lambda (system)
         (let* ((item (car (operating-system-packages system)))
                (entry (car (manifest-entries (packages->manifest (list item))))))
           (and (eq? (car item) (build-policy-package policy base))
                (equal? '("bin") (cdr item))
                (string=? "bin" (manifest-entry-output entry)))))
       (list os (operating-system-for-image
                 (image (inherit rpi2-barebones-raw-image)
                   (operating-system os)))))))

  (test-assert "OS roots are registered lazily and share a native-output batch"
    (let* ((binding (module-variable (resolve-module '(spartan packages mixed))
                                     'make-native-output-checker))
           (make-checker (variable-ref binding))
           (queries '()))
      ;; Inject metadata responses at the factory boundary, exercising the real
      ;; policy checker instead of its usual per-package hit/miss test override.
      (dynamic-wind
        (lambda ()
          (variable-set!
           binding
           (lambda ()
             (make-checker #:valid? (const #f)
                           #:substitutes (lambda (store paths)
                                           (set! queries (cons paths queries)) paths)))))
        (lambda ()
          (parameterize ((available? (@@ (spartan packages mixed) default-native-output-check)))
            (let* ((a (fixture "queued-policy-a")) (b (fixture "queued-policy-b"))
                   (policy (make-build-policy #:system "armhf-linux" #:mixed-packages (list a)))
                   (os (with-build-policy
                        (operating-system (inherit rpi2-barebones-os)
                          (kernel a) (firmware '()) (packages (list a b)) (services '()))
                        policy)))
              (and (null? queries)
                   (every (lambda (original selected)
                            (string=? (derivation-file-name (drv original "armhf-linux"))
                                      (derivation-file-name (drv selected "armhf-linux"))))
                          (list a b) (operating-system-packages os))
                   (= 1 (length queries))
                   (= 2 (length (car queries)))))))
        (lambda () (variable-set! binding make-checker)))))

  (for-each
   (lambda (hit?)
     (test-assert (if hit? "a substitute wins over transforming a mixed root"
                          "a miss still supplies the selected cross recipe")
       (let* ((base (fixture (if hit? "single-transform-hit" "single-transform-miss")))
              (queries '())
              (transform
               (lambda (p system)
                 (if (string=? (package-name p) (package-name base))
                     (package (inherit p)
                       (version (string-append (package-version p)
                                               (if (%current-target-system) "+cross" "+native"))))
                     p)))
              (policy (make-build-policy #:system "armhf-linux" #:build-system "x86_64-linux"
                                         #:mixed-packages (list base)
                                         #:package-transform transform)))
         (parameterize ((available? (lambda (p candidate system)
                                     (set! queries (cons (package-version p) queries)) hit?)))
           (let* ((selected (drv (build-policy-package policy base) "armhf-linux"))
                  (expected-base (if hit? base
                                     (package (inherit base) (version "1+cross"))))
                  (expected (if hit? (drv expected-base "armhf-linux")
                                (package-cross-derivation store expected-base "arm-linux-gnueabihf"
                                                          "x86_64-linux" #:graft? #f))))
             (and (member "1" queries)
                  (string=? (derivation-file-name selected) (derivation-file-name expected))))))))
   '(#t #f))

  (test-assert "a corrected native repair is used before cross compilation"
    (let* ((base (fixture "repaired-mixed-root"))
           (corrected (package (inherit base) (version "repaired")))
           (policy
            (make-build-policy
             #:system "armhf-linux" #:build-system "x86_64-linux"
             #:mixed-packages (list base)
             #:package-transform
             (lambda (p system) (if (eq? p base) corrected p)))))
      (parameterize ((available? (lambda (p candidate system)
                                  ;; The original is unavailable; its ordinary
                                  ;; repair has a usable native substitute.
                                  (and (string=? (package-name p) (package-name corrected))
                                       (string=? (package-version p) "repaired")))))
        (string=?
         (derivation-file-name
          (drv (build-policy-package policy base) "armhf-linux"))
         (derivation-file-name (drv corrected "armhf-linux"))))))

  (test-assert "hidden dependencies check upstream then the corrected recipe on a miss"
    (let* ((child (fixture "required-hidden-child"))
           (fixed (package (inherit child) (version "2")))
           (base (package (inherit (fixture "required-hidden-parent"))
                   (arguments (list #:builder #~(begin #$child (mkdir #$output))))))
           (queries '())
           (policy
            (make-build-policy
             #:system "armhf-linux"
             #:package-transform (lambda (p system) (if (eq? p child) fixed p)))))
      (parameterize ((available? (lambda (p candidate system)
                                  (set! queries (cons p queries))
                                  (and (string=? (package-name p) (package-name fixed))
                                       (string=? (package-version p) "2")))))
        (let ((selected (drv (build-policy-package policy base) "armhf-linux")))
          (and (memq child queries)
               (any (lambda (p) (and (string=? (package-name p) (package-name fixed))
                                    (string=? (package-version p) "2"))) queries)
               (member (derivation-file-name (drv fixed "armhf-linux"))
                       (map derivation-input-path (derivation-inputs selected))))))))

  (test-assert "runtime packages and same-platform image tools use the same transform"
    (let* ((base (fixture "required-role-probe"))
           (fixed (package (inherit base) (version "2")))
           (policy (make-build-policy
                    #:system "x86_64-linux" #:build-system "x86_64-linux"
                    #:package-transform (lambda (p system) (if (eq? p base) fixed p)))))
      (and (string=? (derivation-file-name (drv fixed "x86_64-linux"))
                     (derivation-file-name
                      (drv (build-policy-package policy base) "x86_64-linux")))
           (string=? (derivation-file-name (drv fixed "x86_64-linux"))
                     (derivation-file-name
                      (drv (build-policy-package policy base #:role 'build) "x86_64-linux"))))))

  (test-assert "replacing a policy removes its host fallback without stacking fixes"
    (let* ((base (fixture "host-fallback-replacement"))
           (fixed (package (inherit base) (version "2")))
           (host-policy
            (make-build-policy #:system "armhf-linux"
                               #:package-transform
                               (lambda (p system) (if (eq? p base) fixed p))))
           (plain-policy (make-build-policy #:system "armhf-linux"))
           (selected (build-policy-package host-policy base)))
      (and (string=? (derivation-file-name (drv fixed "armhf-linux"))
                     (derivation-file-name (drv selected "armhf-linux")))
           (string=? (derivation-file-name (drv base "armhf-linux"))
                     (derivation-file-name
                      (drv (build-policy-package plain-policy selected) "armhf-linux"))))))

  (for-each
   (lambda (already-selected?)
     (test-assert
         (string-append "active OS policy preserves a native hit's builder references"
                        (if already-selected? " (selected)" " (unselected)"))
       (let* ((suffix (if already-selected? "selected" "unselected"))
              (child (fixture (string-append "native-hit-gexp-child-" suffix)))
              (base (package
                      (inherit (fixture (string-append "native-hit-gexp-parent-" suffix)))
                      ;; This dependency exists only in the builder gexp.
                      (arguments (list #:builder #~(begin #$child (mkdir #$output))))))
               (policy (make-raspberry-pi-aarch64-build-policy
                       #:mixed-packages (list base child)))
              (queries '()))
         (parameterize ((available? (lambda (p candidate system)
                                     (set! queries (cons (%active-build-policy) queries))
                                     (eq? p base))))
           (let* ((p (if already-selected? (build-policy-package policy base) base))
                  (selected (parameterize ((%active-build-policy policy))
                              (lower p "aarch64-linux")))
                  ;; Use a separate store cache: deriving the upstream graph
                  ;; first in STORE would hide the policy leak being tested.
                  (upstream (with-store original-store
                              (package-derivation original-store base "aarch64-linux"
                                                  #:graft? #f))))
             (and (pair? queries) (every not queries)
                  (string=? (derivation-file-name upstream)
                            (derivation-file-name selected))))))))
   '(#t #f))

  (test-assert "an upstream native hit cuts off transformation and dependency traversal"
    (let* ((child (fixture "hit-child"))
           (base (fixture "hit-parent" (list child)))
           (calls '()) (queries '()))
      (parameterize ((available? (lambda (p candidate system)
                                  (set! queries (cons (package-name p) queries)) #t)))
        (call-with-values
            (lambda ()
              (make-native-first-package-mapper
               (lambda (p system) (set! calls (cons p calls)) p)))
          (lambda (rewrite owns?)
            (let ((p (rewrite base)))
              (and (string=? (derivation-file-name (drv base "x86_64-linux"))
                             (derivation-file-name (drv p "x86_64-linux")))
                   (null? calls) (equal? queries '("hit-parent")))))))))

  (test-assert "a cached parent is checked before its declared mixed child is rewritten"
    ;; Regression model for the PulseAudio drift: a cache-hit parent must stop
    ;; policy traversal, so its declared input is neither queried nor
    ;; transformed into a different native recipe.
    (let* ((child (fixture "cached-parent-child"))
           (base (fixture "cached-parent" (list child)))
           (transformed '())
           (queries '())
           (policy
            (make-build-policy
             #:system "aarch64-linux" #:build-system "x86_64-linux"
             #:mixed-packages (list child)
             #:package-transform
             (lambda (p system)
               (set! transformed (cons (package-name p) transformed))
               (if (eq? p child) (package (inherit p) (version "drifted")) p)))))
      (parameterize ((available? (lambda (p candidate system)
                                   (set! queries (cons (package-name p) queries))
                                   (eq? p base))))
        (let ((selected (build-policy-package policy base)))
          (and (string=? (derivation-file-name (drv base "aarch64-linux"))
                         (derivation-file-name (drv selected "aarch64-linux")))
               (equal? queries '("cached-parent"))
               (null? transformed))))))

  (test-assert "OS policy lowering does not reuse a cached unselected service reference"
    (let* ((child (fixture "cached-os-service-child"))
           (reference (computed-file "cached-os-service-reference"
                        #~(begin #$(file-append child "/payload") (mkdir #$output))))
            (policy (make-raspberry-pi-aarch64-build-policy #:mixed-packages (list child)))
           (upstream (lower reference "aarch64-linux"))
           (selected
            (parameterize ((%graft? #f))
              (run-with-store store
                ((@@ (spartan system build-policy) call-with-build-policy) policy
                 (lambda () (lower-object reference "aarch64-linux" #:target #f))))))
           (expected (package-cross-derivation store child "aarch64-linux-gnu"
                                                "x86_64-linux" #:graft? #f)))
      (and (member (derivation-file-name expected)
                   (map derivation-input-path (derivation-inputs selected)))
           (string=? (derivation-file-name upstream)
                     (derivation-file-name (lower reference "aarch64-linux"))))))

  (for-each
   (lambda (hit?)
     (test-assert (string-append "a suspended " (if hit? "native hit" "fallback")
                                 " restores the handler's policy and its own resumed context")
       (let* ((suffix (if hit? "hit" "miss"))
              (resumed? #f)
              (pause (build-pause (fixture (string-append "policy-pause-request-" suffix))
                                  (lambda (same?) (set! resumed? same?))))
              (first (package (inherit (fixture (string-append "policy-pausing-" suffix)))
                       (arguments (list #:builder #~(begin #$pause (mkdir #$output))))))
              (second (fixture (string-append "policy-after-pause-" suffix)))
               (policy (make-raspberry-pi-aarch64-build-policy #:mixed-packages (list second)))
              (requests 0) (handler-policy #f) (sibling #f))
         (parameterize ((available? (lambda (p candidate system) (and hit? (eq? p first))))
                        (%graft? #f))
           (run-with-store store
             ((@@ (spartan system build-policy) call-with-build-policy) policy
              (lambda ()
                (lambda (store)
                  (with-build-handler
                   (lambda (continue store things mode)
                     (set! requests (+ requests 1))
                     (set! handler-policy (%active-build-policy))
                     (set! sibling
                           (run-with-store store
                             (lower-object second "aarch64-linux" #:target #f)))
                     (continue #f))
                   ((lower-object first "aarch64-linux" #:target #f) store))))))
           (let ((expected (package-cross-derivation store second "aarch64-linux-gnu"
                                                    "x86_64-linux" #:graft? #f)))
             (and (positive? requests) resumed?
                  (eq? policy handler-policy)
                  (not (%active-build-policy))
                  (not ((@@ (spartan packages mixed) %active-package-mapper)))
                  (string=? (derivation-file-name expected) (derivation-file-name sibling))))))))
   '(#t #f))

  (test-assert "a parent miss retains an available child without rewriting it"
    (let* ((child (fixture "retained-child"))
           (base (fixture "missing-parent" (list child))) (fixed '()))
      (parameterize ((available? (lambda (p candidate system) (eq? p child))))
        (call-with-values
            (lambda ()
              (make-native-first-package-mapper
               (lambda (p system)
                 (set! fixed (cons (package-name p) fixed))
                     (if (eq? p base) (package (inherit p) (version "fixed")) p))))
          (lambda (rewrite owns?)
            (let ((selected (drv (rewrite base) "x86_64-linux")))
               (and (equal? fixed '("missing-parent"))
                   (member (derivation-file-name (drv child "x86_64-linux"))
                           (map derivation-input-path (derivation-inputs selected))))))))))

  (test-assert "a mixed adapter prefers the exact upstream recipe on a hit"
    (let* ((library (fixture "fallback-library"))
           (base (package (inherit (fixture "fallback-consumer"))
                   (propagated-inputs (list library)))))
      (parameterize
          ((available? (lambda (p candidate system) (eq? p candidate))))
        (call-with-values
            (lambda () (make-native-first-package-mapper (lambda (p system) p)))
          (lambda (rewrite owns?)
            (let ((p (rewrite (package-with-compilation-system
                               base #:system "x86_64-linux"))))
              (string=? (derivation-file-name (drv base "armhf-linux"))
                        (derivation-file-name (drv p "armhf-linux")))))))))

  (test-assert "implicit cross-build tools receive host fixes, not target fixes"
    (call-with-values
        (lambda ()
          (make-native-first-package-mapper
           (lambda (p system)
             (if (string=? (package-name p) "bash-minimal")
                 (package (inherit p) (name (string-append system "-shell")))
                 p))))
      (lambda (rewrite owns?)
        (let* ((p (rewrite (package-with-compilation-system hello #:system "x86_64-linux")))
               (bag (package->bag p "armhf-linux" #f #:graft? #f))
               (shell (find (lambda (input)
                              (and (package? (cadr input))
                                   (string=? (package-name (cadr input)) "bash-minimal")))
                            (bag-build-inputs bag))))
          (and shell
               (string-prefix? "x86_64-linux-shell-"
                               (bag-name (package->bag (cadr shell) "x86_64-linux" #f #:graft? #f))))))))

  (test-assert "native-first mixed fallbacks retain security replacements and their architecture"
    (let* ((security-package (fixture "security-replacement"))
           (base (package (inherit (fixture "security-original"))
                   (replacement security-package))))
      (call-with-values
          (lambda () (make-native-first-package-mapper (lambda (p system) p)))
        (lambda (rewrite owns?)
          (let* ((p (rewrite (package-with-compilation-system base #:system "x86_64-linux")))
                 (bag (package->bag p "armhf-linux" #f #:graft? #t)))
            (and (string-prefix? "security-replacement-" (bag-name bag))
                 (string=? "x86_64-linux" (bag-system bag))
                 (string=? "arm-linux-gnueabihf" (bag-target bag))))))))

  (test-assert "importing Pi policies leaves unopted-in native packages unchanged"
    (and (eq? genimage (@ (gnu packages flashing-tools) genimage))
         (eq? qemu-minimal (@ (gnu packages virtualization) qemu-minimal))
         (string=? (derivation-file-name (drv hello "x86_64-linux"))
                   (derivation-file-name (lower hello "x86_64-linux")))))

  (test-assert "Poppler's fallback retains labelled inputs when adding native gettext"
    (let ((fixed (aarch64-package-transform poppler "x86_64-linux")))
      (and (lookup-package-native-input fixed "gettext")
           (lookup-package-native-input fixed "pkg-config")
           (bag? (package->bag fixed "x86_64-linux" #f #:graft? #f)))))

  (for-each
   (lambda (entry)
      (let* ((system (car entry)) (forced (cadr entry)) (label (caddr entry))
             (make-policy (if (string=? system "armhf-linux")
                              make-raspberry-pi-armhf-build-policy
                              make-raspberry-pi-aarch64-build-policy))
            (marked (fixture (string-append "marked-" system "-" label)))
            (ordinary (fixture (string-append "ordinary-" system "-" label)))
             (policy (make-policy
                      #:build-system "x86_64-linux"
                      #:force-package-transform (or forced (lambda (p system) p))
                     #:mixed-packages (list marked))))
       (test-assert (string-append system " " label ": selective cross fallback")
         (let ((normal (package->bag (build-policy-package policy ordinary) system #f))
               (mixed (package->bag (build-policy-package policy marked) system #f)))
           (and (string=? system (bag-system normal)) (not (bag-target normal))
                (string=? "x86_64-linux" (bag-system mixed))
                (string=? (if (string=? system "armhf-linux")
                              "arm-linux-gnueabihf" "aarch64-linux-gnu")
                          (bag-target mixed)))))
       (test-assert (string-append system " " label ": image tools query only their host architecture")
         (let ((systems '()))
           (parameterize ((available? (lambda (p candidate system)
                                       (set! systems (cons system systems)) #t)))
             (let ((tool (build-policy-package policy genimage #:role 'build)))
               (and (string=? (derivation-file-name (drv genimage "x86_64-linux"))
                             (derivation-file-name (drv tool "x86_64-linux")))
                    (pair? systems) (every (lambda (s) (string=? s "x86_64-linux")) systems))))))
       (test-assert (string-append system " " label
                                   (if (not forced)
                                       ": a substitute wins for a mixed root"
                                       ": a forced package overrides the substitute"))
         (parameterize ((available? (const #t)))
            (let ((fresh (make-policy
                          #:build-system "x86_64-linux"
                          #:force-package-transform (or forced (lambda (p system) p)))))
             (if (not forced)
                 (string=?
                  (derivation-file-name (drv guile-3.0 system))
                  (derivation-file-name
                   (drv (build-policy-package fresh guile-3.0) system)))
                 (not (string=?
                       (derivation-file-name (drv guile-3.0 system))
                       (derivation-file-name
                        (drv (build-policy-package fresh guile-3.0) system))))))))
       (test-assert (string-append system " " label ": same-platform marked requests stay native")
          (let* ((native (make-policy
                          #:build-system system
                          #:force-package-transform (or forced (lambda (p system) p))
                         #:mixed-packages (list marked)))
                (bag (package->bag (build-policy-package native marked) system #f)))
           (and (string=? system (bag-system bag)) (not (bag-target bag)))))))
   (list (list "armhf-linux" #f "armhf")
         (list "aarch64-linux" #f "aarch64")
         (list "aarch64-linux" aarch64-cortex-a53-guile-transform "A53"))))

(define runner (test-runner-current))
(test-end "build-policy")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
