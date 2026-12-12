;; Lower the remote-evaluation helpers used before an OS is deployed.  No SSH
;; session, package builds or public substitute queries are needed.
(use-modules (gnu)
             (gnu bootloader grub)
             (gnu machine)
             (gnu packages gnupg)
             (guix derivations)
             (guix gexp)
             (guix grafts)
             (guix modules)
             (guix monads)
             (guix packages)
             (guix store)
             (guix utils)
             (spartan packages build-fixes)
             (spartan packages mixed)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-64))

(define available? (@@ (spartan packages mixed) %native-outputs-available?))
(available? (const #t))

(test-begin "policy-deploy")

(define plain-os
  (operating-system
    (host-name "policy-deploy")
    (bootloader (bootloader-configuration (bootloader grub-bootloader)))
    (file-systems (cons (file-system
                         (device (file-system-label "Guix"))
                         (mount-point "/") (type "ext4"))
                       %base-file-systems))))

(define* (test-machine os deploy #:optional (remote (lambda args (error "unexpected remote call"))))
  (machine
    (operating-system os)
    (environment
     (environment-type
      (name 'policy-test)
      (deploy-machine deploy)
      (machine-remote-eval remote)
      (roll-back-machine (lambda args (error "unexpected rollback")))))))

(define (context)
  (list (%active-build-policy) (%current-system)
        (%current-target-system) (%build-role)))

;; ARMhf management hosts compose platform fixes with their fallback test policy.
(define (armhf-host-transform p system)
  (disable-tests-package-transform (armhf-package-transform p system) system))

(define (dependency-paths roots)
  (define seen (make-hash-table))
  (define (walk drv)
    (let ((path (derivation-file-name drv)))
      (unless (hash-ref seen path)
        (hash-set! seen path #t)
        (for-each (compose walk derivation-input-derivation)
                  (derivation-inputs drv)))))
  (for-each walk roots)
  (hash-map->list (lambda (path value) path) seen))

(with-store store
  (parameterize ((%graft? #f)
                 (%current-system "x86_64-linux")
                 (%current-target-system #f))
    (define armhf-policy
      (make-build-policy #:system "armhf-linux"
                         #:package-transform armhf-host-transform))
    (define aarch64-policy
      (make-build-policy #:system "aarch64-linux"
                         #:package-transform aarch64-package-transform))

    ;; Reuse the same gexp and store connection so cached unselected file-like
    ;; objects cannot accidentally satisfy a later policy-scoped request.
    (define remote-exp
      (with-extensions (list guile-gcrypt)
        #~(begin (use-modules (gcrypt hash)) #t)))
    ;; Model (guix remote)'s trampoline dependencies.  Its private trampoline
    ;; procedure is optimized away in the installed, compiled Guix module.
    (define remote-program
      (with-imported-modules (source-module-closure '((guix repl)))
        #~(primitive-load #$(program-file "remote-exp.scm" remote-exp))))
    (define (remote-lowering os)
      (let* ((policy (operating-system-build-policy os))
             ;; SSH remote evaluation passes its configured system explicitly,
             ;; even when the caller's current system is the x86 build host.
             (system (if policy (build-policy-system policy) "x86_64-linux")))
        (run-with-store store
          (deploy-machine
           (test-machine
            os (lambda (machine) (machine-remote-eval machine remote-exp))
            (lambda (machine exp)
              ;; Same dependency boundaries and lowering options as (guix remote),
              ;; without the subsequent connection, transfer and remote execution.
              (lower-gexp remote-program #:system system
                          #:target #f #:guile-for-build #f)))))))
    (define (paths lowered)
      (dependency-paths
       (map derivation-input-derivation (lowered-gexp-inputs lowered))))

    (for-each
     (lambda (hit?)
       (parameterize ((available?
                       (lambda (p candidate system)
                         (or hit?
                             (not (member (package-name p)
                                          '("guile-gcrypt" "libgcrypt" "libgpg-error")))))))
         (let* ((upstream
                 (package-derivation store libgpg-error "armhf-linux" #:graft? #f))
                (fixed
                 (package-derivation
                  store (armhf-host-transform libgpg-error "armhf-linux")
                  "armhf-linux" #:graft? #f))
                (os (with-build-policy plain-os
                      ;; Availability decisions belong to each policy instance.
                      (make-build-policy #:system "armhf-linux"
                                         #:package-transform armhf-host-transform)))
                (selected (paths (remote-lowering os))))
           (test-assert
               (if hit? "remote helper retains an exact native guile-gcrypt hit"
                   "ARMhf remote-exp.scm disables libgpg-error tests on a miss")
             (member (derivation-file-name (if hit? upstream fixed)) selected))
           (test-assert
               (if hit? "native hit does not introduce the fallback test policy"
                   "ARMhf remote helper does not schedule the tests-enabled libgpg-error")
             (not (member (derivation-file-name (if hit? fixed upstream)) selected))))))
     '(#t #f))

    (parameterize ((available?
                    (lambda (p candidate system)
                      (not (member (package-name p)
                                   '("guile-gcrypt" "libgcrypt" "libgpg-error"))))))
      (let* ((lowered (remote-lowering (with-build-policy plain-os aarch64-policy)))
             (upstream (package-derivation store libgpg-error "aarch64-linux"
                                           #:graft? #f)))
        (test-assert "AArch64 remote helper retains its own platform's libgpg-error recipe"
          (member (derivation-file-name upstream) (paths lowered)))
        (test-equal "AArch64 remote helper runs its interpreter on the output platform"
          "aarch64-linux"
          (derivation-system
           (derivation-input-derivation (lowered-gexp-guile lowered))))))

    (test-equal "plain remote helper is unchanged after policy-scoped lowering"
      (lowered-gexp-sexp (remote-lowering plain-os))
      (lowered-gexp-sexp
       (run-with-store store
         (lower-gexp remote-program #:system "x86_64-linux"
                     #:target #f #:guile-for-build #f))))

    (for-each
     (lambda (policy)
       (let* ((construction #f) (execution #f)
              (os (if policy (with-build-policy plain-os policy) plain-os))
              (before (context))
              (machine
               (test-machine os
                 (lambda (machine)
                   (set! construction (context))
                   (lambda (store)
                     (set! execution (context))
                     (values #t store)))))
              (expected (if policy
                            (list policy (build-policy-system policy) #f 'runtime)
                            before)))
         (run-with-store store (deploy-machine machine))
         (test-equal "machine policy covers construction and execution"
           (list expected expected) (list construction execution))
         (test-equal "deployment restores the caller's context"
           before (context))))
     (list armhf-policy aarch64-policy #f armhf-policy))

    (test-assert "deployment resets an inherited build role and global cross target"
      (parameterize ((%build-role 'build)
                     (%current-target-system "aarch64-linux-gnu"))
        (let ((before (context)))
          (and (equal?
                (list armhf-policy "armhf-linux" #f 'runtime)
                (run-with-store store
                  (deploy-machine
                   (test-machine (with-build-policy plain-os armhf-policy)
                     (lambda (machine)
                       (lambda (store) (values (context) store)))))))
               (equal? before (context))))))

    (for-each
     (lambda (construction?)
       (let ((before (context)))
         (test-error "deployment exceptions propagate" 'policy-deploy-error
           (run-with-store store
             (deploy-machine
              (test-machine (with-build-policy plain-os armhf-policy)
                (lambda (machine)
                  (if construction?
                      (throw 'policy-deploy-error)
                      (lambda (store) (throw 'policy-deploy-error))))))))
         (test-equal "deployment errors restore policy and architecture"
           before (context))
         (test-assert "deployment errors restore the package mapper"
           (not ((@@ (spartan packages mixed) %active-package-mapper))))))
     '(#t #f))

    (let* ((before (context)) (handler-context #f) (resumed-context #f)
           (pause (run-with-store store
                    (lower-object (computed-file "policy-deploy-pause"
                                    #~(mkdir #$output)))))
           (machine
            (test-machine (with-build-policy plain-os armhf-policy)
              (lambda (machine)
                (lambda (store)
                  (build-things store (list (derivation-file-name pause)))
                  (set! resumed-context (context))
                  (values #t store))))))
      (with-build-handler
       (lambda (continue store things mode)
         (set! handler-context (context))
         (continue #f))
       (run-with-store store (deploy-machine machine)))
      (test-equal "suspended deployment restores the build handler's context"
        before handler-context)
      (test-equal "resumed deployment reinstalls its own machine policy"
        (list armhf-policy "armhf-linux" #f 'runtime) resumed-context)
      (test-equal "completed deployment restores context after suspension"
        before (context)))))

(define runner (test-runner-current))
(test-end "policy-deploy")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
