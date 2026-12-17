;; Real AArch64 GLib/GI recipes with deterministic availability metadata.
;; No packages are built and no public substitute server is required.
(use-modules (spartan packages mixed))
(define availability (@@ (spartan packages mixed) %native-outputs-available?))
(availability (const #t))
(use-modules (gnu packages glib)
             (gnu system images raspberrypi)
             (guix derivations)
             (guix packages)
             (guix store)
             (spartan system build-policy)
             (spartan packages build-fixes)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "upstream-glib")

(with-store store
  (define gi (@@ (gnu packages glib) gobject-introspection-minimal))
  (define packages (list glib gi))
  (define upstream
    (map (lambda (p) (package-derivation store p "aarch64-linux" #:graft? #f)) packages))
  (define paths
    (append-map (lambda (drv)
                  (map (lambda (output) (derivation-output-path (cdr output)))
                       (derivation-outputs drv)))
                upstream))
  (define transforms '())
  ;; Kossel's Pi 3/A53 factory includes the GObject Introspection libdir fix.
  ;; GLib and GI are ordinary (non-mixed) packages, so the upstream hit wins.
  (define policy
     (make-raspberry-pi-aarch64-build-policy
      #:force-package-transform aarch64-cortex-a53-guile-transform
     #:build-system "x86_64-linux"
     #:package-transform
     (lambda (p system) (set! transforms (cons p transforms)) p)))
  (parameterize
      ((availability
        (lambda (p candidate system)
          ((@@ (spartan packages mixed) native-candidate-usable?)
           store p candidate system
           #:valid? (lambda (store path) (member path paths))
           #:substitutes (lambda (store paths) '())))))
    (for-each
     (lambda (p expected)
       (let ((selected (package-derivation store (build-policy-package policy p)
                                           "aarch64-linux" #:graft? #f)))
         (test-equal (string-append (package-name p) ": exact upstream derivation on a hit")
           (derivation-file-name expected) (derivation-file-name selected))))
     packages upstream)
    (test-assert "cached GLib and GI never reach the platform or host transform"
      (null? transforms))))

(define runner (test-runner-current))
(test-end "upstream-glib")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
