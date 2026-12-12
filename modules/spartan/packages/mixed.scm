(define-module (spartan packages mixed)
  #:use-module (guix build-system)
  #:use-module ((guix config) #:select (%system))
  #:use-module (guix derivations)
  #:use-module (guix gexp)
  #:use-module (guix grafts)
  #:use-module (guix memoization)
  #:use-module (guix monads)
  #:use-module (guix packages)
  #:use-module (guix platform)
  #:use-module (guix store)
  #:use-module (guix utils)
  #:use-module (ice-9 match)
  #:use-module (ice-9 vlist)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:export (package-with-compilation-system
            make-mixed-compilation-rewriter
            map-compilation-package
            make-compilation-package-mapper
            make-native-first-package-mapper
            make-native-output-checker
            native-outputs-available?
            native-package-outputs-available?))

(define make-mixed-compilation-rewriter
  (memoize
   (lambda* (#:key (replacements '()) (system %system)
                  (runtime-system "aarch64-linux")
                  (package-transform (lambda (p system) p))
                  (native-output-check check-native-outputs)
                  (forced-package-transform (lambda (p system) p))
                  (consumers '()))
     "Return a runtime dependency rewriter with explicit mixed CONSUMERS.
Route declared runtime inputs, propagated libraries and replacements before
adapting selected packages.  A consumer whose exact upstream outputs are local or
substitutable is returned unchanged; its transform and cross compilation run only
on a miss.  Native consumers align duplicate selected inputs; cross consumers
retain their build-machine tools.  PACKAGE-TRANSFORM takes a package and output
system and forms native candidates and cross recipes.  Build policies supply
callbacks that are idempotent within each effective compilation context.
No packages or platform fixes are selected by default."
     (let ((system (gnu-triplet->nix-system system))
           (runtime-system (gnu-triplet->nix-system runtime-system)))
       (define (rewrite-input input)
         (match input
           ((label (? package? p) outputs ...)
            (let ((selected (rewrite p)))
              (if (eq? selected p) input (cons* label selected outputs))))
           (_ input)))

       (define (rewrite-native-input input)
         (match input
           ((label (? package? p) outputs ...)
            (if (memq p consumers)
                (cons* label (rewrite p) outputs)
                input))
           (_ input)))

       (define rewrite
         (mlambdaq (p)
           (let ((selected (rewrite-package p)))
             (if (memq p consumers)
                 (package-with-compilation-system selected #:system system
                                                  #:upstream p
                                                  #:forced-package-transform forced-package-transform
                                                  #:package-transform package-transform
                                                  #:native-output-check native-output-check)
                 selected))))

       (define (rewrite-package p)
         ;; Native-original-first.  This rewriter now runs only during
         ;; lowering (from SELECT-PACKAGE), so checking availability here is
         ;; safe.  A cached native recipe must stop traversal before any input
         ;; or propagated reference is rewritten.
         (let* ((p (or (assq-ref replacements p) p))
                (fixed (forced-package-transform p runtime-system)))
           (if (native-output-check fixed fixed runtime-system)
               fixed
               (let* ((original-inputs (package-inputs p))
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
                       ;; Retain context-sensitive upstream inputs until lowering.
                       (inputs (map rewrite-input (package-inputs p)))
                       (native-inputs
                        (if (%current-target-system)
                            (package-native-inputs p)
                            (map rewrite-native-input (package-native-inputs p))))
                       (propagated-inputs
                        (map rewrite-input (package-propagated-inputs p)))
                       (replacement (and=> (package-replacement p) rewrite))))))))

       (lambda (package)
         (parameterize ((%current-system runtime-system) (%current-target-system #f))
           (rewrite package)))))))

;; Keep recipe transformations inside an adapter: changing the arguments on
;; the outer package would leave the recipe captured by its lowerer unchanged.
(define %compilation-packages (make-weak-key-hash-table))
(define %compilation-fallbacks (make-weak-key-hash-table))
(define %compilation-transforms (make-weak-key-hash-table))
(define %compilation-forced-transforms (make-weak-key-hash-table))
(define %compilation-upstreams (make-weak-key-hash-table))
(define %compilation-output-checks (make-weak-key-hash-table))
(define %native-output-preparers (make-weak-key-hash-table))
(define %native-first-originals (make-weak-key-hash-table))

(define (input-packages inputs)
  (filter-map (match-lambda
               ((_ (? package? p) _ ...) p)
               (_ #f))
              inputs))

(define (prepare-native-outputs check packages system)
  (let ((prepare (hashq-ref %native-output-preparers check)))
    (when prepare (prepare packages system))))

;; A fallback bag can reference packages only through its builder gexps (for
;; example Linux-PAM's configure flags capture an upstream DocBook file-append).
;; Route those references too, but suspend the mapper while lowering each chosen
;; package: a native hit must retain its entire original graph.  Only scoped
;; fallback references re-enable mapping in their own native/cross context.
(define %active-package-mapper (make-parameter #f))
(define %mapper-cache-id (allocate-store-connection-cache 'native-first-lowering))
(define %object-cache-id (@@ (guix store) %object-cache-id))

(define (with-lowering-parameters parameters values thunk)
  ;; Build accumulation suspends and resumes lowering through delimited
  ;; continuations.  Restore the caller's context on suspension and reinstall
  ;; this context on resumption, instead of leaving parameters globally changed
  ;; until the monadic computation eventually completes.
  (lambda (store)
    (let ((previous #f))
      (dynamic-wind
        (lambda () (set! previous (map (lambda (p value) (p value)) parameters values)))
        (lambda () ((thunk) store))
        (lambda () (for-each (lambda (p value) (p value)) parameters previous))))))

(define (with-package-mapper mapper thunk)
  ;; Guix 2bc642182 keys its shared object cache by object/system/target/graft?,
  ;; not by the dynamic compiler context.  Isolate that cache per mapper, also
  ;; for intermediate file-like objects: a cached file-append/computed-file can
  ;; otherwise bypass the package compiler completely.  Keep the unmodified
  ;; context separate and retain nested cache updates when switching back.
  (define (remember context cache contexts)
    (vhash-consq context cache (vhash-delq context contexts)))
  (define (cache-for context contexts)
    (match (vhash-assq context contexts)
      ((_ . cache) cache)
      (#f vlist-null)))
  (lambda (store)
    (let* ((previous (%active-package-mapper))
           (mval (with-lowering-parameters (list %active-package-mapper) (list mapper) thunk)))
      (if (eq? previous mapper)
          (mval store)
          (let* ((contexts (remember previous
                                     (store-connection-cache store %object-cache-id)
                                     (store-connection-cache store %mapper-cache-id)))
                 (selected (set-store-connection-cache
                            (set-store-connection-cache store %mapper-cache-id contexts)
                            %object-cache-id (cache-for mapper contexts))))
            (call-with-values
                (lambda () (mval selected))
              (lambda (value store)
                (let ((contexts
                       (remember mapper
                                 (store-connection-cache store %object-cache-id)
                                 (store-connection-cache store %mapper-cache-id))))
                  (values value
                          (set-store-connection-cache
                           (set-store-connection-cache store %mapper-cache-id contexts)
                           %object-cache-id (cache-for previous contexts)))))))))))

(define %package-compiler
  ((@@ (guix gexp) gexp-compiler-lower) (@@ (guix packages) package-compiler)))
(define-gexp-compiler fallback-package-compiler (@@ (guix packages) <package>)
  compiler =>
  (lambda (p system target)
    (let ((rewrite (%active-package-mapper)))
      (with-package-mapper #f
        (lambda ()
          (%package-compiler (if rewrite (rewrite p) p) system target)))))
  expander =>
  ((@@ (guix gexp) gexp-compiler-expand) (@@ (guix packages) package-compiler)))

(define-record-type <fallback-input>
  (fallback-input mapper object)
  fallback-input?
  (mapper fallback-input-mapper)
  (object fallback-input-object))

(define-gexp-compiler fallback-input-compiler <fallback-input>
  compiler =>
  (lambda (input system target)
    (with-package-mapper (fallback-input-mapper input)
      (lambda ()
        (lower-object (fallback-input-object input) system #:target target))))
  ;; Lowering a file-append returns its base derivation; only its expander adds
  ;; the suffix.  Preserve that expander (and gexp-input's output selection)
  ;; rather than expanding every wrapped object to its default output path.
  expander =>
  (lambda (input lowered output)
    (let* ((object (fallback-input-object input))
           (expand (or ((@@ (guix gexp) lookup-expander) object)
                       (and (struct? lowered)
                            ((@@ (guix gexp) lookup-expander) lowered))
                       (@@ (guix gexp) default-expander))))
      (expand object lowered output))))

(define (map-compilation-package transform package)
  "Apply TRANSFORM to PACKAGE's recipe, retaining any compilation adapters."
  (match (hashq-ref %compilation-packages package)
    ((base . system)
     (package-with-compilation-system
       (map-compilation-package transform base) #:system system
       #:upstream (and=> (hashq-ref %compilation-upstreams package)
                         (lambda (p) (map-compilation-package transform p)))
       #:package-transform (or (hashq-ref %compilation-transforms package)
                               (lambda (p system) p))
       #:forced-package-transform (or (hashq-ref %compilation-forced-transforms package)
                                      (lambda (p system) p))
       #:native-output-check (or (hashq-ref %compilation-output-checks package)
                                check-native-outputs)
      #:fallback (or (hashq-ref %compilation-fallbacks package) identity)))
    (#f (transform package))))

(define* (make-compilation-package-mapper transform #:key (deep? #t))
  "Return a memoized dependency mapper applying TRANSFORM inside adapters.
TRANSFORM changes a single recipe; explicit dependencies, graft replacements,
and, when DEEP? is true, implicit build inputs are visited recursively.  Adapted
packages are unwrapped, mapped and adapted again with their original compilation
platform.  This keeps recipe fixes inside the lowerer's captured recipe."
  (define (adapted? package)
    (hashq-ref %compilation-packages package))

  (define (rewrite-input input)
    (match input
      ((label (? package? package) outputs ...)
       (cons* label (rewrite package) outputs))
      (_ input)))

  (define (mapped-build-system system)
    (define lower (build-system-lower system))
    (build-system
      (inherit system)
      (lower
       (lambda args
         ;; A lowerer may decline a system/target by returning #f.  Preserve
         ;; that result so package->bag reports the proper package error.
         (and=> (apply lower args)
                (lambda (lowered)
                  (bag
                    (inherit lowered)
                    (build-inputs (map rewrite-input (bag-build-inputs lowered)))
                    (host-inputs (map rewrite-input (bag-host-inputs lowered)))
                    (target-inputs (map rewrite-input (bag-target-inputs lowered))))))))))

  ;; Let Guix handle explicit inputs, replacements and memoization.  Its deep
  ;; mapper would also clone adapted packages *after* our transformation, losing
  ;; their adapter registration.  Instead handle implicit inputs only on plain
  ;; recipes, and cut recursion at adapters after mapping their captured recipe.
  (define rewrite
    (package-mapping
     (lambda (package)
       (if (adapted? package)
           (map-compilation-package rewrite package)
           (let ((selected (transform package)))
             (if deep?
                 (package/inherit selected
                   (build-system
                    (mapped-build-system (package-build-system selected))))
                 selected))))
     adapted?
     #:deep? #f))
  rewrite)

(define* (make-native-first-package-mapper transform
                                          #:key (native-output-check check-native-outputs)
                                          (forced-package-transform (lambda (p system) p))
                                          (select-package (lambda (p system target) p)))
  "Return two procedures: a lazy native-first mapper and its ownership predicate.
An exact native hit on the untouched upstream recipe is returned as-is, without
calling TRANSFORM or SELECT-PACKAGE.  Only a miss applies TRANSFORM, which takes
a recipe and its output system, and visits fallback inputs.  Build policies
supply callbacks that are idempotent within each compilation context.
FORCED-PACKAGE-TRANSFORM has the same signature and runs before the output check;
its default is identity.
Compilation adapters are retained, so each input is selected in its own eventual
native/cross context, rather than the enclosing image's architecture.
SELECT-PACKAGE may select an adapter for a newly encountered fallback dependency;
it runs only after the original native-output check misses."
  (define owned (make-weak-key-hash-table))
  (define (owns? p)
    (or (hashq-ref owned p)
        (eq? map-inputs (hashq-ref %compilation-fallbacks p))))
  (define (input x)
    (match x
      ((label (? package? p) outputs ...) (cons* label (rewrite p) outputs))
      ;; Computed sources/snippets can introduce their own package references.
      ;; They need the same scoped cache as references in recipe arguments.
      ((label (? file-like? object) outputs ...)
       (cons* label (scoped-input object) outputs))
      (_ x)))
  ;; Scope mapping to references in recipe arguments, not the whole bag builder:
  ;; build systems can lower their native Guile directly before consuming those
  ;; arguments.  Its original recipe must not inherit the caller's mapper.
  (define scoped-input (memoize (lambda (object) (fallback-input rewrite object))))
  (define (reference object)
    (cond ((gexp-input? object)
           (gexp-input (reference (gexp-input-thing object))
                       (gexp-input-output object)
                       #:native? (gexp-input-native? object)))
          ((gexp? object) (argument object))
          ((pair? object) (cons (reference (car object)) (reference (cdr object))))
          ((file-like? object) (scoped-input object))
          (else object)))
  (define (map-arguments args)
    ;; Reference constraints can contain bare packages or gexp-input records,
    ;; not just gexps.  Route them too: otherwise checking an unwanted library
    ;; (for example Qt in zbar-minimal) lowers an untouched cross dependency
    ;; graph, bypassing native-only fallbacks and the selected package fixes.
    (match args
      (() '())
      ((key value rest ...)
       (cons* key ((if (memq key '(#:allowed-references #:disallowed-references))
                       reference argument) value)
              (map-arguments rest)))))
  (define (argument object)
    (cond
     ((gexp? object)
      ((@@ (guix gexp) make-gexp)
       (map (lambda (input)
              (if (gexp-input? input)
                  (gexp-input (reference (gexp-input-thing input))
                              (gexp-input-output input)
                              #:native? (gexp-input-native? input))
                  input))
            ((@@ (guix gexp) gexp-references) object))
       ((@@ (guix gexp) gexp-self-modules) object)
       (map reference ((@@ (guix gexp) gexp-self-extensions) object))
       ((@@ (guix gexp) gexp-proc) object)
       ((@@ (guix gexp) %gexp-location) object)))
     ((pair? object) (cons (argument (car object)) (argument (cdr object))))
     ;; Some build systems also retain SOURCE as a file-like keyword argument.
     ;; Leave package-valued arguments such as #:guile to the build system.
     ((and (not (package? object)) (file-like? object)) (scoped-input object))
     (else object)))
  (define (map-inputs fixed)
    (let ((bs (package-build-system fixed)))
      (define (lower . args)
        (and=> (apply (build-system-lower bs) args)
               (lambda (lowered)
                 ;; In particular, SCons declines cross targets with #f.  Do not
                 ;; inspect bag fields or queue siblings unless lowering succeeds.
                 ;; Only a fallback reaches this point.  Queue siblings before
                 ;; wrapping them, keeping build and output contexts apart.
                 (prepare-native-outputs
                  native-output-check (input-packages (bag-build-inputs lowered))
                  (bag-system lowered))
                 (prepare-native-outputs
                  native-output-check
                  (filter (lambda (p)
                            (or (not (bag-target lowered))
                                (hashq-ref %compilation-packages p)))
                          (input-packages (append (bag-host-inputs lowered)
                                                  (bag-target-inputs lowered))))
                  (gnu-triplet->nix-system (or (bag-target lowered) (bag-system lowered))))
                 (bag
                   (inherit lowered)
                   (build-inputs (map input (bag-build-inputs lowered)))
                   (host-inputs (map input (bag-host-inputs lowered)))
                   (target-inputs (map input (bag-target-inputs lowered)))
                   (arguments (map-arguments (bag-arguments lowered)))))))
      (package
        (inherit fixed)
        (inputs (map input (package-inputs fixed)))
        (native-inputs (map input (package-native-inputs fixed)))
        (propagated-inputs (map input (package-propagated-inputs fixed)))
        (replacement (and=> (package-replacement fixed) rewrite))
        (build-system (build-system (inherit bs) (lower lower))))))
  (define rewrite
    (memoize
     (lambda (base)
       (if (owns? base)
           base
           (let ((adapter (hashq-ref %compilation-packages base)))
             (define choose
               (memoize
                (lambda (system target)
                  (parameterize ((%current-system system)
                                 (%current-target-system target))
                    ;; Apply required fixes to this recipe before checking its
                    ;; outputs.  Keep bootstrap variants and routed inputs intact.
                    (let* ((destination (gnu-triplet->nix-system (or target system)))
                           (fixed (forced-package-transform base destination)))
                       (if (and (not target)
                                (native-output-check fixed fixed system))
                           fixed
                           (let ((candidate (transform fixed destination)))
                             (if (and (not (eq? candidate fixed))
                                      (not target)
                                      (native-output-check candidate candidate
                                                           destination))
                                 ;; Exact native hit after the ordinary
                                 ;; transform: stop policy traversal.  When
                                 ;; the transform is identity the original
                                 ;; check already covered this recipe, so do
                                 ;; not repeat its availability query.
                                 candidate
                                 (let ((selected (select-package base system target)))
                                   (if (eq? base selected)
                                       (map-inputs candidate)
                                       (rewrite selected)))))))))))
             (define selected
               (if adapter
                   ;; Keep the original candidate outside the fallback adapter.
                   ;; Inheriting a captured lowerer and changing its propagated
                   ;; fields would otherwise change profile metadata but not
                   ;; the actual bag, hiding incompatible native library paths.
                    (package-with-compilation-system
                     (car adapter) #:system (cdr adapter)
                     #:upstream (hashq-ref %compilation-upstreams base)
                     #:forced-package-transform forced-package-transform
                     #:package-transform transform
                     #:native-output-check native-output-check
                     ;; The adapter has already selected and transformed this
                     ;; root in its actual compilation context.  Route its
                     ;; inputs without selecting it again as a native candidate.
                     #:fallback map-inputs)
                   (package
                     (inherit base)
                     (build-system
                      (build-system
                        (name 'native-first)
                         (description "Select transformed native outputs before compilation")
                        (lower
                         (lambda* (name #:key system target #:allow-other-keys)
                           (package->bag (choose system target) system target
                                         #:graft? #f)))))
                     (propagated-inputs
                      (package-propagated-inputs
                       (choose (%current-system) (%current-target-system))))
                     (replacement
                      (package-replacement
                       (choose (%current-system) (%current-target-system)))))))
             (hashq-set! owned selected #t)
             (hashq-set! %native-first-originals selected base)
             selected)))))
  (values rewrite owns?))

(define* (native-outputs-available? store package system
                                    #:key (valid? valid-path?)
                                    (substitutes substitutable-paths))
  ;; Only inspect outputs.  Graft analysis can realize prerequisites, so keep it
  ;; disabled for this query; normal grafting of the chosen package is unchanged.
  (parameterize ((%current-system system)
                 (%current-target-system #f)
                 (%active-package-mapper #f)
                 (%graft? #f))
    (let* ((drv (package-derivation store package system #:graft? #f))
           (paths (map (lambda (output) (derivation-output-path (cdr output)))
                       (derivation-outputs drv)))
           (missing (remove (lambda (path) (valid? store path)) paths)))
      (or (null? missing)
          (and (substitutable-derivation? drv)
               (let ((available (substitutes store missing)))
                 (every (lambda (path) (member path available)) missing)))))))

(define* (native-candidate-usable? store package candidate system
                                   #:key (valid? valid-path?)
                                   (substitutes substitutable-paths))
  (and (native-outputs-available? store package system
                                  #:valid? valid? #:substitutes substitutes)
       ;; A native output embeds its original propagated paths.  A routed
       ;; candidate must match them exactly or the resulting profile diverges.
       ;; When the candidate is the same recipe the equality is trivial; avoid
       ;; deriving it twice for every native check.
       (or (eq? package candidate)
           (parameterize ((%current-system system)
                          (%current-target-system #f)
                          (%active-package-mapper #f)
                          (%graft? #f))
             (string=?
              (derivation-file-name
               (package-derivation store package system #:graft? #f))
              (derivation-file-name
               (package-derivation store candidate system #:graft? #f)))))))

(define (default-native-output-check package candidate system)
  (with-store store
    (native-candidate-usable? store package candidate system)))

;; Private so tests can model hits and misses without relying on cache state.
(define %native-outputs-available? (make-parameter default-native-output-check))

(define (check-native-outputs package candidate system)
  ((%native-outputs-available?) package candidate system))

(define* (make-native-output-checker #:key (valid? valid-path?)
                                    (substitutes substitutable-paths)
                                    (batch-size 256))
  "Return a native-output check and a lazy package-registration procedure.
Register roots or fallback siblings with their native output SYSTEM.  The first
missing-output lookup lowers that frontier's untouched upstream recipes on one
connection and queries distinct missing paths in batches.  Cache positive and
negative metadata by exact store path for this checker, never across policy
invocations."
  (define pending (make-hash-table))
  (define registered (make-hash-table))
  (define results (make-hash-table))
  (define unknown (list 'unknown))
  (define (register packages system)
    (let* ((system (gnu-triplet->nix-system system))
           (seen (or (hash-ref registered system)
                     (let ((seen (make-hash-table)))
                       (hash-set! registered system seen)
                       seen))))
      (for-each
       (lambda (p)
         (let ((p (let unwrap ((p p))
                    (cond ((hashq-ref %native-first-originals p) => unwrap)
                          ((hashq-ref %compilation-packages p)
                           => (lambda (entry) (unwrap (car entry))))
                          (else p)))))
           (unless (hashq-ref seen p)
             (hashq-set! seen p #t)
             (hash-set! pending system (cons p (hash-ref pending system '()))))))
       packages)))
  (define (lookup store paths system)
    (let ((frontier (reverse (hash-ref pending system '()))))
      ;; Drain first: native candidates with routed libraries can recursively
      ;; check another candidate while their derivations are being computed.
      (hash-set! pending system '())
      (let* ((prefetched
              (parameterize ((%current-system system) (%current-target-system #f)
                             (%active-package-mapper #f) (%graft? #f))
                (append-map
                 (lambda (p)
                   (let ((drv (package-derivation store p
                                                  system #:graft? #f)))
                     (if (substitutable-derivation? drv)
                         (map (lambda (output) (derivation-output-path (cdr output)))
                              (derivation-outputs drv))
                         '())))
                 frontier)))
             (missing
              (filter (lambda (path)
                        (and (eq? unknown (hash-ref results path unknown))
                             (not (valid? store path))))
                      (delete-duplicates (append paths prefetched) string=?))))
        (let loop ((missing missing))
          (unless (null? missing)
            (let* ((size (min batch-size (length missing)))
                   (batch (take missing size))
                   (available (substitutes store batch)))
              ;; A failing query never records a miss for its paths.
              (for-each (lambda (path)
                          (hash-set! results path (not (not (member path available)))))
                        batch)
              (loop (drop missing size)))))
        (filter (lambda (path)
                  (or (valid? store path) (eq? #t (hash-ref results path))))
                paths))))
  (define (check package candidate system)
    (if (eq? (%native-outputs-available?) default-native-output-check)
        (with-store store
          (native-candidate-usable?
           store package candidate system #:valid? valid?
           #:substitutes (lambda (store paths) (lookup store paths system))))
        ;; Honor the same override as unbatched adapters and avoid all prefetch
        ;; work when tests explicitly model native hits or misses.
        (check-native-outputs package candidate system)))
  (unless (and (integer? batch-size) (exact? batch-size) (> batch-size 0))
    (error "native-output batch size must be a positive integer" batch-size))
  (hashq-set! %native-output-preparers check register)
  (values check register))

(define* (native-package-outputs-available? package system
                                            #:optional (candidate package))
  "Whether PACKAGE's native outputs for SYSTEM are local or substitutable.
CANDIDATE defaults to PACKAGE and must have the same derivation for an exact
native hit."
  ((%native-outputs-available?) package candidate system))

(define (compilation-target compilation-system system target)
  (let ((destination (gnu-triplet->nix-system (or target system))))
    (and (not (string=? compilation-system destination))
         (or target
             (platform-system->target destination)
             (error "platform has no cross-compilation target" destination)))))

(define package-with-compilation-system
  (memoize
   (lambda* (base #:key (system %system) (fallback identity)
                   (upstream #f)
                   (forced-package-transform (lambda (p system) p))
                   (package-transform (lambda (p system) p))
                   (native-output-check check-native-outputs))
     "Compile BASE for SYSTEM with PACKAGE-TRANSFORM; used after an exact upstream
miss.  The transformed recipe is built natively when its own outputs are
available, otherwise cross-compiled from the runner platform.  Same-platform
selection needs no query.  PACKAGE-TRANSFORM takes a package and output system.
Build policies supply callbacks that are idempotent in each compilation context.
FORCED-PACKAGE-TRANSFORM has the same signature and runs on
the exact recipe before the output check, and on the fallback recipe before
PACKAGE-TRANSFORM.  FALLBACK routes the transformed recipe's inputs on a miss or
same-platform request.  Preserve output paths without copying."
     (let ((fallback-system (gnu-triplet->nix-system system)))
       (define (route-input input)
         (match input
           ((label (? package? dependency) outputs ...)
            (cons* label
                   (package-with-compilation-system
                     dependency #:system fallback-system #:fallback fallback
                     #:forced-package-transform forced-package-transform
                     #:native-output-check native-output-check
                     #:package-transform package-transform)
                   outputs))
           (_ input)))

       (define (route-inputs inputs)
         (prepare-native-outputs
          native-output-check (input-packages inputs)
          (gnu-triplet->nix-system (or (%current-target-system) (%current-system))))
         (map route-input inputs))

       ;; Apply required fixes in the eventual output context, before either
       ;; substitute selection or fallback routing.  Native build-machine copies
       ;; of the same adapter must not capture target-only fixes.
       (define exact-for
         (memoize (lambda (destination)
                    (parameterize ((%current-system destination)
                                   (%current-target-system #f))
                      (forced-package-transform (or upstream base) destination)))))
       (define native-for
         (memoize
          (lambda (destination)
            (let ((exact (exact-for destination)))
              (package
                (inherit exact)
                (location (package-location exact))
                (replacement (package-replacement exact))
                ;; Guix expands propagated inputs in the enclosing consumer's
                ;; context.  A native hit inside a cross build must retain its
                ;; original native dependency paths, including nested libraries.
                ;; Bind them to that native platform without policy transforms
                ;; or availability queries; their derivations remain unchanged.
                (propagated-inputs
                 (parameterize ((%current-system destination)
                                (%current-target-system #f))
                   (map (match-lambda
                          ((label (? package? p) outputs ...)
                           (cons* label (package-with-compilation-system
                                         p #:system destination) outputs))
                          (input input))
                        (package-propagated-inputs exact)))))))))
       (define candidate-for
         (memoize
          (lambda (destination)
            (let ((fixed (forced-package-transform base destination)))
              (package
                (inherit fixed)
                (location (package-location fixed))
                (replacement (package-replacement fixed))
                (propagated-inputs (route-inputs (package-propagated-inputs fixed))))))))
       (define corrected-for
         (memoize
          (lambda (destination)
            ;; Ordinary transform of the exact recipe, before dependency
            ;; routing.  A native hit on this form must stop traversal.
            (parameterize ((%current-system destination)
                           (%current-target-system #f))
              (package-transform (exact-for destination) destination)))))
       (define selection-for
         (memoize
          (lambda (destination)
            (cond
             ;; Same-platform requests compile; no output query is needed.
             ((string=? fallback-system destination) (cons destination 'same-platform))
              ;; Check the exact recipe after required fixes, before routing.
              ((let ((exact (exact-for destination)))
                 (native-output-check exact exact destination))
               (cons destination 'native-original))
              ;; A miss may still be repaired by the ordinary transform and
              ;; then matched to an available substitute; check this before
              ;; choosing cross compilation.  An identity transform changes no
              ;; output path, so reuse the negative lookup above.
              ((let* ((exact (exact-for destination))
                      (corrected (corrected-for destination)))
                 (and (not (eq? corrected exact))
                      (native-output-check corrected corrected destination)))
               (cons destination 'native-corrected))
             (else (cons fallback-system 'cross))))))

       (define (recipe-for destination)
         (case (cdr (selection-for destination))
           ((native-original) (native-for destination))
           ((native-corrected)
            ;; Exact native hit on the corrected recipe: retain its dependency
            ;; graph and do not route it through the fallback mapper.
            (corrected-for destination))
           (else
            (fallback (package-transform (candidate-for destination)
                                         destination)))))

        (define* (lower name #:key system target #:allow-other-keys)
          (let* ((destination (gnu-triplet->nix-system (or target system)))
                 (compilation-system (car (selection-for destination)))
                 (target (compilation-target compilation-system system target)))
            ;; The callback itself, as well as its deferred fields, must see the
            ;; chosen compilation context rather than the caller's native one.
            (parameterize ((%current-system compilation-system)
                           (%current-target-system target))
              (package->bag (recipe-for destination) compilation-system target
                            #:graft? #f))))

       (define (recipe-at-construction)
         (let* ((destination (gnu-triplet->nix-system
                              (or (%current-target-system) (%current-system))))
                (compilation-system (car (selection-for destination)))
                (target (compilation-target compilation-system
                                            (%current-system)
                                            (%current-target-system))))
           (parameterize ((%current-system compilation-system)
                          (%current-target-system target))
             (recipe-for destination))))

       (define adapted
         (package
           (inherit base)
            (location (package-location base))
            (arguments
             (package-arguments (recipe-at-construction)))
           (build-system
            (build-system
              (name 'mixed-compilation)
              (description "Prefer native substitutes, otherwise compile on a selected platform")
              (lower lower)))
           (propagated-inputs
            (package-propagated-inputs (recipe-at-construction)))
           (replacement
            (let* ((destination (gnu-triplet->nix-system
                                 (or (%current-target-system) (%current-system))))
                   (compilation-system (car (selection-for destination)))
                   (target (compilation-target compilation-system
                                               (%current-system)
                                               (%current-target-system))))
              (parameterize ((%current-system compilation-system)
                             (%current-target-system target))
                (and=> (package-replacement (recipe-for destination))
                       (lambda (replacement)
                         (package-with-compilation-system
                           replacement #:system fallback-system
                           #:forced-package-transform forced-package-transform
                          #:native-output-check native-output-check
                           #:fallback fallback #:package-transform package-transform))))))))
       (hashq-set! %compilation-packages adapted (cons base fallback-system))
       (hashq-set! %compilation-upstreams adapted upstream)
       (hashq-set! %compilation-forced-transforms adapted forced-package-transform)
        (hashq-set! %compilation-fallbacks adapted fallback)
        (hashq-set! %compilation-transforms adapted package-transform)
        (hashq-set! %compilation-output-checks adapted native-output-check)
       adapted))))
