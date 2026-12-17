(use-modules (spartan packages mixed))
((@@ (spartan packages mixed) %native-outputs-available?) (const #f))
(use-modules (gnu)
             (gnu image)
             ((gnu packages admin) #:select (sudo))
             ((gnu packages dns) #:select (avahi))
             ((gnu packages fonts) #:select (font-gnu-unifont))
             (gnu packages glib)
             (gnu packages gnupg)
             ((gnu packages gtk) #:select (pango))
             (gnu packages guile)
             (gnu packages linux)
             ((gnu packages package-management) #:select (guix))
             (gnu packages xml)
             (gnu services shepherd)
             (gnu system image)
             (gnu system images raspberrypi)
             (guix build-system)
             (guix derivations)
             (guix gexp)
             (guix grafts)
             (guix monads)
             (guix packages)
             (guix profiles)
             (guix store)
             (guix utils)
             (spartan packages build-fixes)
             (spartan packages moonraker)
             (spartan packages moonraker-provider-shepherd)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "policy-runtime")

(define (a53-flags? p system)
  ;; The refactored selector applies forced fixes at lowering time, so inspect
  ;; the effective bag rather than the constructor's inherited arguments.
  (parameterize ((%current-system system) (%current-target-system #f))
    (string-contains
     (object->string
      (bag-arguments (package->bag p system #f #:graft? #f)))
     "--fix-cortex-a53-843419")))

(for-each
 (lambda (transform system cortex?)
   (for-each
    (lambda (base)
      (for-each
       (lambda (cross?)
         (test-assert
             (string-append system (if cortex? " Cortex-A53" "") " Guile "
                            (package-version base) (if cross? " cross" " native")
                            ": idempotent forced and ordinary transforms select SDK and linker corrections")
           (parameterize ((%current-system (if cross? "x86_64-linux" system))
                          (%current-target-system
                           (and cross? (if (string=? system "armhf-linux")
                                           "arm-linux-gnueabihf" "aarch64-linux-gnu"))))
              (let* ((policy (make-build-policy
                              #:system system #:build-system (%current-system)
                              #:mixed-packages (list base)
                              #:package-transform transform
                              #:forced-package-transform
                              (if cortex? aarch64-cortex-a53-guile-transform
                                  (lambda (p system) p))))
                     (fixed (build-policy-package policy base))
                     (bag (package->bag fixed (%current-system) (%current-target-system)
                                        #:graft? #f))
                     (text (object->string (bag-arguments bag))))
                (and (eq? fixed (build-policy-package policy fixed))
                    (eq? cortex? (and (string-contains text "--fix-cortex-a53-843419") #t))
                    (eq? cross? (and (string-contains text "use-native-sdk-preprocessor") #t))
                    (eq? cross? (and (string-contains text "use-native-sdk-pkg-config") #t))
                    (not (string-contains text "--disable-jit")))))))
       '(#f #t)))
    (list guile-3.0 guile-3.0-latest)))
 (list armhf-package-transform aarch64-package-transform aarch64-package-transform)
 '("armhf-linux" "aarch64-linux" "aarch64-linux") '(#f #f #t))

(test-assert "Pi 3 kernel native hit keeps the upstream derivation under the active OS policy"
  (let* ((base (@ (nongnu packages linux) linux-arm64-generic))
          (policy (make-raspberry-pi-aarch64-build-policy
                   #:force-package-transform aarch64-cortex-a53-guile-transform)))
    (parameterize (((@@ (spartan packages mixed) %native-outputs-available?)
                    (lambda (p candidate system) (eq? p base))))
      (let* ((selected
              (with-store store
                (parameterize ((%graft? #f) (%active-build-policy policy))
                  (run-with-store store
                    (lower-object (build-policy-package policy base)
                                  "aarch64-linux" #:target #f)))))
             ;; Do not prime the selected derivation's store cache upstream.
             (upstream
              (with-store store
                (package-derivation store base "aarch64-linux" #:graft? #f))))
        (string=? (derivation-file-name upstream)
                  (derivation-file-name selected))))))

(for-each
 (lambda (os system cortex?)
   (let* ((policy (operating-system-build-policy os))
          (kernel (operating-system-kernel os))
          (firmware (car (operating-system-firmware os))))
     (test-assert (string-append system (if cortex? " A53" "") ": kernel and firmware are mixed")
       (every (lambda (p)
                (let ((bag (package->bag p system #f #:graft? #f)))
                  (and (string=? "x86_64-linux" (bag-system bag))
                       (string=? (if (string=? system "armhf-linux")
                                     "arm-linux-gnueabihf" "aarch64-linux-gnu")
                                 (bag-target bag)))))
              (list kernel firmware)))
     (test-equal (string-append system ": firmware is the uncompressed recipe")
       "linux-firmware-uncompressed" (package-name firmware))
     (test-assert (string-append system ": Guix, Avahi and both GLib variants stay native on misses")
       (every (lambda (p)
                (let ((bag (package->bag (build-policy-package policy p)
                                         system #f #:graft? #f)))
                  (and (string=? system (bag-system bag))
                       (not (bag-target bag)))))
              (list guix avahi glib (@@ (gnu packages glib) glib-minimal))))
     (test-equal (string-append system (if cortex? " A53" "") ": board Guile fix is explicit")
       cortex?
       (and (a53-flags? (build-policy-package policy guile-3.0) system) #t))
     (test-assert (string-append system ": reapplying the policy does not stack adapters")
       (let ((again (with-build-policy os policy)))
         (and (eq? kernel (operating-system-kernel again))
              (equal? (operating-system-packages os) (operating-system-packages again)))))
     (with-store store
       (parameterize ((%current-system system) (%current-target-system #f) (%graft? #f))
         (test-assert (string-append system (if cortex? " A53" "") ": fallback profiles are coherent")
           (every
            (lambda (os)
               (run-with-store store
                 ((@@ (spartan system build-policy) call-with-build-policy) policy
                  (lambda ()
                    (check-for-collisions
                     (packages->manifest
                      (service-value (fold-services (operating-system-services os)
                                                    #:target-type profile-service-type)))
                     system)))))
            (list os (operating-system-for-image
                      (os->image os #:type (if (string=? system "armhf-linux")
                                              rpi2-image-type rpi-image-type))))))))))
 (list rpi2-barebones-os rpi3-barebones-os rpi4-barebones-os)
 '("armhf-linux" "aarch64-linux" "aarch64-linux") '(#f #t #f))

(test-assert "replacing an inherited A53 policy removes the board-specific fix"
  (let* ((os (with-build-policy rpi3-barebones-os %rpi4-build-policy))
         (guile (find (lambda (p) (string=? (package-name p) "guile"))
                      (operating-system-packages os))))
    (not (a53-flags? guile "aarch64-linux"))))

(test-assert "ARM-only fixes do not alter AArch64 or x86 recipes"
  (every (lambda (p)
            (and (not (eq? p (armhf-package-transform p "armhf-linux")))
                 (eq? p (armhf-package-transform p "aarch64-linux"))
                 (eq? p (armhf-package-transform p "x86_64-linux"))))
          (list linux-pam glib kbd)))

(test-assert "ARMhf platform fixes leave formerly test-only recipes unchanged"
  (every (lambda (p) (eq? p (armhf-package-transform p "armhf-linux")))
         (list libgpg-error util-linux util-linux+udev)))

(test-assert "the policy wrapper prevents duplicate platform flags, phases or source patches"
  (every
   (lambda (transform system)
     (let ((transform (make-idempotent-package-transform transform)))
       (every (lambda (base)
                (let* ((fixed (transform base system))
                       (copy (package (inherit fixed))))
                  (and (eq? fixed (transform fixed system))
                       (eq? copy (transform copy system)))))
              (list kbd glib pango libgpg-error util-linux util-linux+udev))))
   (list armhf-package-transform aarch64-package-transform)
   '("armhf-linux" "aarch64-linux")))

(test-assert "common sandbox and test fallbacks retain their fixes"
  (and (string-contains (object->string
                        (package-arguments (armhf-package-transform sudo "armhf-linux")))
                       "--enable-tmpfiles.d=/tmp/dummy")
       (string-contains
        (object->string
         (package-arguments (aarch64-package-transform gobject-introspection "x86_64-linux")))
         "-Dlibdir=lib")))

;; Inspect the generated builder, not the outer lazy wrapper's arguments.  A
;; native source-build miss must carry the fix through Unifont's build-only
;; FontForge input and then FontForge's Pango input, with introspection intact.
(define (bag-input bag label)
  (cadr (assoc label (append (bag-build-inputs bag) (bag-host-inputs bag)))))
(define (configure-flags expression)
  (and (pair? expression)
       (if (eq? (car expression) #:configure-flags)
           (cadr expression)
           (or (configure-flags (car expression)) (configure-flags (cdr expression))))))

(test-assert "ARMhf kbd's generated builder enables large-file directory scanning"
  (with-store store
    (let* ((drv (package-derivation store (build-policy-package %rpi2-build-policy kbd)
                                    "armhf-linux" #:graft? #f))
           (builder (last (derivation-builder-arguments drv)))
           (flags (eval (configure-flags (call-with-input-file builder read))
                        (current-module))))
      (member "CPPFLAGS=-D_FILE_OFFSET_BITS=64" flags))))

(for-each
 (lambda (base)
   (for-each
    (lambda (system policy)
    (test-equal (string-append system ": a " (package-name base)
                                 " native hit keeps its upstream recipe")
        (with-store store
          (derivation-file-name
           (package-derivation store base system #:graft? #f)))
        (parameterize (((@@ (spartan packages mixed) %native-outputs-available?) (const #t)))
          (with-store store
            (derivation-file-name
             (package-derivation store (build-policy-package policy base) system #:graft? #f))))))
    '("armhf-linux" "aarch64-linux")
     (list (make-raspberry-pi-armhf-build-policy)
           (make-raspberry-pi-aarch64-build-policy))))
 (list kbd util-linux util-linux+udev))

(for-each
 (lambda (system policy)
   (test-assert (string-append system ": Unifont's native FontForge/Pango fallback has coherent library paths")
     (parameterize ((%current-system system) (%current-target-system #f) (%graft? #f))
       (let* ((font (package->bag (build-policy-package policy font-gnu-unifont)
                                  system #f #:graft? #f))
              (fontforge (package->bag (bag-input font "fontforge") system #f #:graft? #f))
              (pango (bag-input fontforge "pango")))
         (with-store store
           (let* ((drv (package-derivation store pango system #:graft? #f))
                  (builder (last (derivation-builder-arguments drv)))
                  (flags (eval (configure-flags (call-with-input-file builder read))
                               (current-module))))
             (and (string=? system (derivation-system drv))
                  (member "-Dlibdir=lib" flags)
                  (member "-Dintrospection=enabled" flags))))))))
 '("armhf-linux" "aarch64-linux") (list %rpi2-build-policy %rpi4-build-policy))

(for-each
 (lambda (system policy)
    (test-equal (string-append system ": a Pango native hit keeps its upstream recipe")
     (with-store store
        (derivation-file-name
         (package-derivation store pango system #:graft? #f)))
     (parameterize (((@@ (spartan packages mixed) %native-outputs-available?) (const #t)))
       (with-store store
         (derivation-file-name
          (package-derivation store (build-policy-package policy pango) system #:graft? #f))))))
 '("armhf-linux" "aarch64-linux")
 ;; Fresh policies keep these hit decisions independent from the forced misses.
  (list (make-raspberry-pi-armhf-build-policy)
        (make-raspberry-pi-aarch64-build-policy)))

(test-assert "EXSLT crypto remains enabled under the ARM policy"
  (lookup-package-input (build-policy-package %rpi2-build-policy libxslt) "libgcrypt"))

(test-assert "Linux-PAM's embedded DocBook reference retains the selected ARM crypto recipe"
  (with-store store
    (let* (;; Prime the original DocBook/file-append lowering cache in this store,
           ;; as unrelated native hits and image tooling can do before the OS.
           (upstream (package-derivation store linux-pam "armhf-linux" #:graft? #f))
           ;; The crypto source recipe is unchanged, but the board's required
           ;; Guile fix reaches its implicit builder on cache misses.
           (original (derivation-file-name
                       (package-derivation
                        store (build-policy-package %rpi2-build-policy libgpg-error)
                        "armhf-linux" #:graft? #f)))
           (seen (make-hash-table)))
      (define (visit drv)
        (let ((name (derivation-file-name drv)))
          (unless (hash-ref seen name)
            (hash-set! seen name #t)
            (for-each (lambda (input) (visit (derivation-input-derivation input)))
                      (derivation-inputs drv)))))
      (parameterize ((%graft? #f) (%active-build-policy %rpi2-build-policy))
        (visit (run-with-store store
                 (lower-object (build-policy-package %rpi2-build-policy linux-pam)
                               "armhf-linux" #:target #f))))
      (hash-ref seen original))))

(test-assert "fallback lowering cannot poison the original ARM Linux-PAM candidate"
  (let ((expected (with-store original-store
                    (derivation-file-name
                     (package-derivation original-store linux-pam "armhf-linux" #:graft? #f)))))
    (with-store store
      (parameterize ((%graft? #f))
        (package-derivation store (build-policy-package %rpi2-build-policy linux-pam)
                            "armhf-linux" #:graft? #f)
        (string=? expected
                  (derivation-file-name
                   (package-derivation store linux-pam "armhf-linux" #:graft? #f)))))))

(test-assert "Pi 3 Moonraker's patch invocation retains the provider patch filename"
  (with-store store
    (define (lower p)
      (run-with-store store
        ((@@ (spartan system build-policy) call-with-build-policy) %rpi3-build-policy
         (lambda () (lower-object p "aarch64-linux" #:target #f)))))
    (parameterize ((%graft? #f))
      (let* ((drv (lower moonraker))
             (provider (lower moonraker-provider-shepherd))
             (patch (string-append
                     (derivation->output-path provider)
                     "/share/moonraker-provider-shepherd/patches/moonraker-0.11.0-shepherd.patch"))
             (expected `(invoke "patch" "--batch" "--fuzz=0" "-p1" "-i" ,patch)))
        (let contains? ((expression
                         (call-with-input-file
                             (last (derivation-builder-arguments drv)) read)))
          (or (equal? expected expression)
              (and (pair? expression)
                   (or (contains? (car expression)) (contains? (cdr expression))))))))))

(define runner (test-runner-current))
(test-end "policy-runtime")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
