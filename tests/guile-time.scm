(use-modules (spartan packages mixed))
;; Required Guile corrections precede selection; other substitutes still win.
((@@ (spartan packages mixed) %native-outputs-available?) (const #t))
(use-modules (gnu packages admin)
             (gnu packages guile)
             (gnu system images ebaz4205)
             (gnu system images parallella)
             (gnu system images raspberrypi)
             (guix build-system)
             (guix gexp)
             (guix packages)
             (guix utils)
             ((nongnu packages linux) #:select (linux-arm64-generic))
             ((spartan packages raspberrypi) #:select (linux-rpi2))
             (spartan packages guile-time)
             (spartan packages build-fixes)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "guile-wide-time")

(define (wide? p)
  (and (string-contains (object->string (package-arguments p))
                        "widen-internal-real-time") #t))

(define (input-signatures inputs)
  (map (lambda (input)
         (cons (car input) (cons (package-full-name (cadr input)) (cddr input))))
       inputs))

(define (argument-code p)
  (map (lambda (x) (if (gexp? x) (gexp->approximate-sexp x) x))
       (package-arguments p)))

(for-each
 (lambda (base)
   (for-each
    (lambda (context)
      (parameterize ((%current-system (car context))
                     (%current-target-system (cdr context)))
        (let ((fixed (guile-with-wide-internal-real-time base)))
          (test-assert (string-append (package-version base) " ARMhf real-time phase")
            (wide? fixed))
          (test-assert "Guile source, bootstrap graph and existing phases survive"
            (and (eq? (package-source base) (package-source fixed))
                 (equal? (input-signatures (package-native-inputs base))
                         (input-signatures (package-native-inputs fixed)))
                 (equal? (input-signatures (package-inputs base))
                         (input-signatures (package-inputs fixed))))))))
    '(("armhf-linux" . #f) ("x86_64-linux" . "arm-linux-gnueabihf")))
   (for-each
    (lambda (system)
      (parameterize ((%current-system system) (%current-target-system #f))
        (test-equal "64-bit build tools and runtimes retain their original arguments"
          (argument-code base)
          (argument-code (guile-with-wide-internal-real-time base)))))
    '("x86_64-linux" "aarch64-linux")))
 (list guile-3.0 guile-3.0-latest))

(parameterize ((%current-system "armhf-linux") (%current-target-system #f))
  (for-each
   (lambda (policy)
     (for-each
      (lambda (base)
        (let* ((selected (build-policy-package policy base))
               (bag (package->bag selected "armhf-linux" #f #:graft? #f)))
          (test-assert "ARMhf boards check corrected Guile even on native hits"
            (string-contains (object->string (bag-arguments bag))
                             "widen-internal-real-time"))))
      (list guile-3.0 guile-3.0-latest)))
   (list %rpi2-build-policy %ebaz4205-build-policy %parallella-build-policy))
  (for-each
   (lambda (base)
     (let* ((selected (build-policy-package %rpi2-build-policy base))
            (bag (package->bag selected "armhf-linux" #f #:graft? #f))
            (guiles (filter (lambda (input) (string=? (car input) "guile"))
                            (append (bag-build-inputs bag) (bag-host-inputs bag)))))
       (test-assert "cached Shepherd retains its original Guile dependencies"
         (and (pair? guiles) (every (lambda (input) (not (wide? (cadr input)))) guiles)))))
   (list shepherd-0.10 shepherd-1.0)))

(parameterize (((@@ (spartan packages mixed) %native-outputs-available?) (const #f)))
  (for-each
   (lambda (make-policy system kernel other-kernel)
     (let* ((policy (make-policy #:build-system "x86_64-linux"))
            (selected (package->bag (build-policy-package policy kernel)
                                     system #f #:graft? #f))
            (other (package->bag (build-policy-package policy other-kernel)
                                  system #f #:graft? #f)))
       (test-assert "each Pi factory selects only its architecture's kernel as a mixed root"
         (and (string=? "x86_64-linux" (bag-system selected))
              (bag-target selected)
              (string=? system (bag-system other))
              (not (bag-target other))))))
   (list make-raspberry-pi-armhf-build-policy make-raspberry-pi-aarch64-build-policy)
   '("armhf-linux" "aarch64-linux")
   (list linux-rpi2 linux-arm64-generic)
   (list linux-arm64-generic linux-rpi2))
  (for-each
   (lambda (context)
     (parameterize ((%current-system (car context))
                    (%current-target-system (cdr context)))
        (let ((policy (make-raspberry-pi-armhf-build-policy
                       #:build-system (car context)
                       #:force-package-transform armhf-guile-time-transform)))
         (for-each
          (lambda (base)
            (let* ((selected (build-policy-package policy base))
                   (bag (package->bag selected (car context) (cdr context) #:graft? #f))
                   (text (object->string (bag-arguments bag))))
              (test-assert "Pi ARMhf native and cross source builds apply the time patch"
                (string-contains text "widen-internal-real-time"))
              (when (cdr context)
                (test-assert "cross source builds retain Guile SDK corrections"
                  (and (string-contains text "use-native-sdk-preprocessor")
                       (string-contains text "use-native-sdk-pkg-config"))))))
          (list guile-3.0 guile-3.0-latest)))))
   '(("armhf-linux" . #f) ("x86_64-linux" . "arm-linux-gnueabihf")))
  (for-each
   (lambda (policy system fixed?)
     (parameterize ((%current-system system) (%current-target-system #f))
       (for-each
        (lambda (base)
          (let ((bag (package->bag (build-policy-package policy base)
                                   system #f #:graft? #f)))
            (test-equal "ARMhf boards select the time fix; AArch64 Pis omit it"
              fixed?
              (and (string-contains (object->string (bag-arguments bag))
                                    "widen-internal-real-time") #t))))
        (list guile-3.0 guile-3.0-latest))))
   (list %ebaz4205-build-policy %parallella-build-policy
         %rpi3-build-policy %rpi4-build-policy %rpi5-build-policy)
   '("armhf-linux" "armhf-linux" "aarch64-linux" "aarch64-linux" "aarch64-linux")
   '(#t #t #f #f #f)))

(define runner (test-runner-current))
(test-end "guile-wide-time")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
