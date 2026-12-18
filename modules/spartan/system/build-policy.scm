(define-module (spartan system build-policy)
  #:use-module (gnu machine)
  #:use-module (gnu services)
  #:use-module (gnu services avahi)
  #:use-module (gnu services base)
  #:use-module (gnu services dbus)
  #:use-module (gnu services monitoring)
  #:use-module (gnu services shepherd)
  #:use-module (gnu services ssh)
  #:use-module (gnu system)
  #:use-module ((gnu packages package-management) #:select (guix))
  #:use-module ((guix config) #:select (%system))
  #:use-module (guix gexp)
  #:use-module (guix memoization)
  #:use-module (guix monads)
  #:use-module (guix packages)
  #:use-module (guix records)
  #:use-module (guix store)
  #:use-module (guix utils)
  #:use-module (spartan packages mixed)
  #:use-module (spartan services klipper)
  #:use-module (spartan services moonraker)
  #:use-module (spartan services nut)
  #:use-module (spartan services spartan-sensor-mesh)
  #:use-module (srfi srfi-1)
  #:export (make-build-policy
            make-idempotent-package-transform
            build-policy? build-policy-system build-policy-build-system
            build-policy-package with-build-policy operating-system-build-policy
            %active-build-policy %build-role))

(define-record-type* <build-policy>
  build-policy %make-build-policy build-policy?
  (system build-policy-system)
  (build-system build-policy-build-system)
  (runtime build-policy-runtime)
  (build build-policy-build)
  (owns? build-policy-owns?)
  (prepare build-policy-prepare))

;; Keep the original recipes so extending/replacing an inherited OS policy does
;; not stack adapters or keep the old board's Guile transformation.
(define %original-packages (make-weak-key-hash-table))

(define (make-idempotent-package-transform transform)
  "Wrap TRANSFORM (package output-system) with context-aware idempotence.
Create the wrapper once per transformation stage and reuse it for recursive
calls.  Recipe properties preserve applied fixes through package inheritance;
native and cross contexts and independently created wrappers remain separate."
  ;; Each caller creates one wrapper per stage.  Recipe properties survive
  ;; package/inherit and dependency routing; no names or global registry are
  ;; needed to recognize a stage's own output.  Compilation contexts stay apart.
  (let ((stage (gensym "package-transform")))
    (define (history p)
      (or (assq-ref (package-properties p) 'spartan-package-transforms) '()))
    (define apply-in-context
      (memoize
       (lambda (p destination system target)
         (let ((key (list stage destination system target)))
           (if (member key (history p))
               p
               (let ((selected (transform p destination)))
                 ;; A no-op keeps its identity and does not trigger a second
                 ;; native-output lookup.  Memoization still covers that input.
                 (if (eq? selected p)
                     p
                     (package/inherit selected
                       (properties
                        (acons 'spartan-package-transforms
                               (cons key (delete-duplicates
                                          (append (history selected) (history p))))
                               (alist-delete 'spartan-package-transforms
                                             (package-properties selected))))))))))))
    (lambda (p destination)
      (apply-in-context p destination (%current-system) (%current-target-system)))))

(define* (make-build-policy #:key system (build-system %system)
                            (mixed-packages '())
                            (forced-package-transform (lambda (p system) p))
                            (package-transform (lambda (p system) p)))
  "Make an explicitly selected native-first OS build policy.
SYSTEM is the OS output architecture; BUILD-SYSTEM is the runner architecture.
FORCED-PACKAGE-TRANSFORM takes a package and output system and applies required
fixes before substitute selection on the OS architecture.  It must preserve
each recipe's dependency graph.  A substitute of the fixed recipe is still
eligible; build-machine packages are not forced.
Every other package, mixed or not, uses its untouched upstream recipe whenever its
exact outputs are local or substitutable.  On a miss, PACKAGE-TRANSFORM runs and
the mixed set decides whether to cross-build.
PACKAGE-TRANSFORM takes a package and output system.  The policy makes both
callbacks idempotent, tracking recipe identity and effective compilation context
rather than package names or versions.  Callbacks need no already-applied marker.
Image tools use it in their own build-system context; platform transforms must
respect the package's effective output system."
  (call-with-values
      (lambda () (make-native-output-checker))
    (lambda (native-output-check prepare)
      (let* ((system (gnu-triplet->nix-system system))
             (build-system (gnu-triplet->nix-system build-system))
             (package-transform (make-idempotent-package-transform package-transform))
             (forced-package-transform
              (make-idempotent-package-transform forced-package-transform))
             (force-package
              ;; Transform each original recipe, including bootstrap variants,
              ;; rather than replacing same-name packages with one final recipe.
              (memoize
               (lambda (p destination)
                 (if (string=? destination system)
                     (parameterize ((%current-system destination)
                                    (%current-target-system #f))
                       (forced-package-transform p destination))
                     p))))
             (runtime
              (make-mixed-compilation-rewriter
               #:runtime-system system #:system build-system
               #:package-transform package-transform
               #:native-output-check native-output-check
               #:forced-package-transform force-package
               #:consumers mixed-packages)))
        (call-with-values
            (lambda ()
              (make-native-first-package-mapper
               package-transform
               #:native-output-check native-output-check
               #:forced-package-transform force-package
               #:select-package
               (lambda (p destination target)
                 ;; Both native output requests and explicit cross requests can
                 ;; reach an original mixed package.  Route both through the
                 ;; same handler so deployment helpers and cross consumers share
                 ;; dependency paths and derivations instead of building twice.
                 (if (and (not (string=? system build-system))
                          (string=? (gnu-triplet->nix-system (or target destination))
                                    system)
                          (memq p mixed-packages))
                     (runtime p)
                     p))))
          (lambda (rewrite owns?)
            (define (remember base selected)
              (hashq-set! %original-packages selected base)
              selected)
            (%make-build-policy
             system build-system
             ;; Native-first ordering is decided lazily when a selected recipe
             ;; is lowered.  Feeding the untouched original to the mapper lets
             ;; an exact native hit cut off all dependency rewriting; the mixed
             ;; rewriter is only consulted from SELECT-PACKAGE on a miss.
             (memoize (lambda (p) (remember p (rewrite p))))
             (memoize (lambda (p) (remember p (rewrite p))))
             owns? prepare)))))))

(define* (build-policy-package policy package #:key (role 'runtime))
  "Select PACKAGE under POLICY.  ROLE is runtime or build (image tooling)."
  (let ((base (or (hashq-ref %original-packages package) package)))
    ((if (eq? role 'build) (build-policy-build policy) (build-policy-runtime policy))
     base)))

(define build-policy-service-type
  (service-type
   (name 'build-policy)
   (extensions '())
   (description "Explicit compilation policy retained by OS/image conversion.")))

(define (operating-system-build-policy os)
  (let ((marker (find (lambda (s) (eq? (service-kind s) build-policy-service-type))
                      (operating-system-user-services os))))
    (and marker (service-value marker))))

(define (with-build-policy os policy)
  "Attach POLICY and route OS packages, firmware, kernel and service packages.
Reapplying a policy replaces the old policy rather than composing board fixes."
  (define (rewrite item)
    ;; System profiles also accept (package "output") entries.  Transform the
    ;; package while preserving the requested output rather than wrapping it in
    ;; an additional package just to make it pass through the board policy.
    (if (pair? item)
        (cons (rewrite (car item)) (cdr item))
        (let ((selected (build-policy-package policy item)))
          ((build-policy-prepare policy) (list selected) (build-policy-system policy))
          selected)))
  ;; TODO: Replace service-specific cases with policy-aware output boundaries:
  ;; select profile packages before manifest construction so propagated inputs
  ;; and search paths agree, and route script/configuration package references
  ;; through the OS-scoped gexp compiler.  Keep image tools in the build role
  ;; and preserve native-first selection.  Walking configuration records alone
  ;; cannot cover package references hidden in procedures or delayed values.
  (define (rewrite-service s)
    (let ((config (service-value s)))
      (cond
       ((eq? (service-kind s) guix-service-type)
        (let* ((base (guix-configuration-guix config)) (selected (rewrite base)))
          (service guix-service-type
                   (guix-configuration
                    (inherit config)
                    (guix selected)
                    (authorized-keys
                     (map (lambda (key)
                            (if (and (file-append? key)
                                     (eq? base (file-append-base key)))
                                (apply file-append selected (file-append-suffix key))
                                key))
                          (guix-configuration-authorized-keys config)))))))
       ((eq? (service-kind s) dbus-root-service-type)
        (service dbus-root-service-type
                 (dbus-configuration (inherit config)
                   (dbus (rewrite ((@@ (gnu services dbus) dbus-configuration-dbus)
                                   config))))))
       ((eq? (service-kind s) udev-service-type)
        (service udev-service-type
                 (udev-configuration (inherit config)
                   (udev (rewrite (udev-configuration-udev config))))))
       ((eq? (service-kind s) avahi-service-type)
        (service avahi-service-type
                 (avahi-configuration (inherit config)
                   (avahi (rewrite (avahi-configuration-avahi config))))))
       ((eq? (service-kind s) openssh-service-type)
        (service openssh-service-type
                 (openssh-configuration (inherit config)
                   (openssh (rewrite (openssh-configuration-openssh config))))))
       ((eq? (service-kind s) prometheus-node-exporter-service-type)
        (service prometheus-node-exporter-service-type
                 (prometheus-node-exporter-configuration (inherit config)
                   (package (rewrite (prometheus-node-exporter-configuration-package config))))))
       ((eq? (service-kind s) upsd-service-type)
        (service upsd-service-type
                 (upsd-configuration (inherit config)
                   (package (rewrite (upsd-configuration-package config))))))
       ((eq? (service-kind s) klipper-service-type)
        (service klipper-service-type
                 (klipper-configuration (inherit config)
                   (package (rewrite (klipper-configuration-package config))))))
       ((eq? (service-kind s) moonraker-service-type)
        (service moonraker-service-type
                 (moonraker-configuration (inherit config)
                   (package (rewrite (moonraker-configuration-package config))))))
       ((eq? (service-kind s) spartan-sensor-mesh-service-type)
        (service spartan-sensor-mesh-service-type
                 (spartan-sensor-mesh-configuration (inherit config)
                   ;; Keep the service's own agent and its helper package in the
                   ;; same selected graph; leaving the agent raw let the
                   ;; generated Shepherd file mix selected and upstream objects.
                   (package
                    (rewrite (spartan-sensor-mesh-configuration-package config)))
                   (nut (and=> (spartan-sensor-mesh-configuration-nut config) rewrite)))))
       (else s))))
  ;; Registration is metadata-only: actual native derivations and substitute
  ;; queries remain lazy until a package needs an availability decision.
  (for-each rewrite
            (append (list (operating-system-kernel os))
                    (operating-system-firmware os)
                    (operating-system-packages os)))
  (operating-system
    (inherit os)
    (kernel (rewrite (operating-system-kernel os)))
    (firmware (map rewrite (operating-system-firmware os)))
    (packages (map rewrite (operating-system-packages os)))
    (essential-services
     ;; Refer to the inherited thunk with the new OS as its self-reference.
     ;; Evaluating the accessor on OS would freeze firmware, kernel, profile,
     ;; accounts and OS-derived files on the old record, including during later
     ;; inheritance/image conversion.  Keep user essential-service extensions.
     (modify-services essential-services
       (shepherd-root-service-type config =>
         (shepherd-configuration (inherit config)
           (shepherd (rewrite (shepherd-configuration-shepherd config)))))))
    (services
     (cons (service build-policy-service-type policy)
           (map rewrite-service
                (remove (lambda (s) (eq? (service-kind s) build-policy-service-type))
                        (operating-system-user-services os)))))))

;; Guix 2bc642182 has no OS-scoped package transformation hook.  The dispatchers
;; delegate unchanged unless an OS explicitly carries a policy.  In particular,
;; importing Raspberry Pi definitions cannot change an ordinary x86 image.
(define %active-build-policy (make-parameter #f))
(define %build-role (make-parameter 'runtime))
(define policy-cache-context
  ;; A distinct identity mapper namespaces raw service/file-like references
  ;; before the OS dispatcher sees them.  Recipe lowering then switches back to
  ;; the unmodified context or to its own fallback mapper as appropriate.
  (memoize (lambda (policy) (lambda (p) p))))
(define with-lowering-parameters
  (@@ (spartan packages mixed) with-lowering-parameters))
(define (call-with-build-policy policy thunk)
  ((@@ (spartan packages mixed) with-package-mapper)
   (policy-cache-context policy)
   (lambda ()
     (with-lowering-parameters (list %active-build-policy) (list policy) thunk))))
(define %package-compiler ((@@ (guix gexp) lookup-compiler) guix))
(define %package-expander ((@@ (guix gexp) lookup-expander) guix))
(define %os-compiler
  ((@@ (guix gexp) gexp-compiler-lower)
   (@@ (gnu system) operating-system-compiler)))

;; Direct derivation requests bypass the gexp compiler, including native-output
;; queries.  Lower each selected recipe in its own cache and routing context;
;; only explicit fallback scopes may introduce more dependency transformations.
(define (without-package-routing lower)
  (lambda args
    ((@@ (spartan packages mixed) with-package-mapper) #f
     (lambda ()
       (with-lowering-parameters (list %active-build-policy) (list #f)
         (lambda () (apply lower args)))))))
(module-set! (resolve-module '(guix packages)) 'package-derivation
             (store-lower
              (without-package-routing (@@ (guix packages) package->derivation))))
(module-set! (resolve-module '(guix packages)) 'package-cross-derivation
             (store-lower
              (without-package-routing (@@ (guix packages) package->cross-derivation))))

(define-gexp-compiler policy-package-compiler (struct-vtable guix)
  compiler =>
  (lambda (p system target)
    (let ((policy (%active-build-policy)))
      ;; Select at the OS gexp boundary, then let the package mapper own its
      ;; dependency graph.  Leaving the OS dispatcher active inside a recipe
      ;; changes even an upstream native hit (and its availability query).
      ;; Scope both construction and execution of the lazy store computation.
      (with-lowering-parameters (list %active-build-policy) (list #f)
        (lambda ()
          (%package-compiler
           (if (or (not policy) ((build-policy-owns? policy) p))
               p
               (build-policy-package
                policy p
                #:role (if (and (eq? (%build-role) 'runtime)
                                (string=? (gnu-triplet->nix-system (or target system))
                                          (build-policy-system policy)))
                           'runtime 'build)))
           system target)))))
  expander => %package-expander)

(define-gexp-compiler policy-os-compiler
  (@@ (gnu system) <operating-system>)
  compiler =>
  (lambda (os system target)
    (let ((policy (operating-system-build-policy os)))
      (if policy
          (call-with-build-policy policy
            (lambda ()
              (with-lowering-parameters (list %build-role) (list 'runtime)
                (lambda () (%os-compiler os (build-policy-system policy) #f)))))
          (%os-compiler os system target))))
  expander => (@@ (guix gexp) default-expander))

;; 'guix system build/reconfigure' and deployment can call this monadic entry
;; point directly rather than use the OS gexp compiler.
(define original-operating-system-derivation operating-system-derivation)
(define (policy-operating-system-derivation os)
  (let ((policy (operating-system-build-policy os)))
    (if policy
        (call-with-build-policy policy
          (lambda ()
            (with-lowering-parameters
             (list %build-role %current-system %current-target-system)
             (list 'runtime (build-policy-system policy) #f)
             (lambda () (original-operating-system-derivation os)))))
        (original-operating-system-derivation os))))

(module-set! (resolve-module '(gnu system)) 'operating-system-derivation
             policy-operating-system-derivation)

;; Deployment lowers more than the OS: even its initial sanity checks and boot
;; parameter queries generate remote programs with package/extension references
;; (notably guile-gcrypt).  Keep the whole per-machine computation in the OS
;; policy, including construction, execution and build-accumulation resumptions.
(define original-deploy-machine deploy-machine)
(define (policy-deploy-machine machine)
  (let ((policy (operating-system-build-policy
                 (machine-operating-system machine))))
    (if policy
        (call-with-build-policy policy
          (lambda ()
            (with-lowering-parameters
             (list %build-role %current-system %current-target-system)
             (list 'runtime (build-policy-system policy) #f)
             (lambda () (original-deploy-machine machine)))))
        (original-deploy-machine machine))))

(module-set! (resolve-module '(gnu machine)) 'deploy-machine
             policy-deploy-machine)
