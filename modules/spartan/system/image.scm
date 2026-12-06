(define-module (spartan system image)
  #:use-module ((gnu bootloader) #:prefix boot:)
  #:use-module (gnu image)
  #:use-module (gnu system)
  #:use-module (gnu system image)
  #:use-module (guix gexp)
  #:use-module (guix utils)
  #:use-module (spartan system build-policy)
  #:use-module (srfi srfi-9))

;; Image wrappers introduce policy scopes outside the OS compiler, notably for
;; bootcfg and assembly tools.  Namespace their lowering cache as well as their
;; parameters, so a routed default Guile cannot contaminate a native recipe hit.
(define-record-type <image-policy-input>
  (image-policy-input thunk policy system role) image-policy-input?
  (thunk image-policy-input-thunk)
  (policy image-policy-input-policy)
  (system image-policy-input-system)
  (role image-policy-input-role))

(define-syntax-rule (with-image-policy policy system role body ...)
  (image-policy-input (lambda () body ...) policy system role))

(define-gexp-compiler image-policy-input-compiler <image-policy-input>
  compiler =>
  (lambda (input system target)
    ((@@ (spartan system build-policy) call-with-build-policy)
     (image-policy-input-policy input)
     (lambda ()
       ((@@ (spartan packages mixed) with-lowering-parameters)
        (list %current-system %current-target-system %build-role)
        (list (image-policy-input-system input) #f (image-policy-input-role input))
        (lambda ()
          (lower-object ((image-policy-input-thunk input))
                        (image-policy-input-system input) #:target #f))))))
  expander => (@@ (guix gexp) default-expander))

;; Version-pinned bridge for Guix 2bc642182.  system-disk-image has no public
;; builder-system argument.  Delegate unchanged for every OS without a policy;
;; never mutate the genimage/QEMU packages shared with ordinary package builds.
(define original-system-disk-image (@@ (gnu system image) system-disk-image))
(define original-system-image system-image)

(define* (policy-system-disk-image img #:key (name "disk-image") bootcfg
                                  bootloader register-closures? (inputs '()))
  (let ((policy (operating-system-build-policy (image-operating-system img))))
    (define (runtime object)
      (with-image-policy policy (build-policy-system policy) 'runtime object))
    (if (not policy)
        (original-system-disk-image img #:name name #:bootcfg bootcfg
                                    #:bootloader bootloader
                                    #:register-closures? register-closures?
                                    #:inputs inputs)
        (with-image-policy policy (build-policy-build-system policy) 'build
          ;; Only the disk-image builder sees these file-like wrappers.  Its OS
          ;; and bootcfg references (including references-graphs) must not become
          ;; host-native or globally cross-compiled when assembly moves hosts.
          (original-system-disk-image
           (image
             (inherit img)
             (operating-system (runtime (image-operating-system img))))
           #:name name #:bootcfg (runtime bootcfg)
           #:bootloader
           (boot:bootloader
             (inherit bootloader)
             (package (runtime (boot:bootloader-package bootloader))))
           #:register-closures? register-closures?
           #:inputs (map (lambda (input)
                           (list (car input) (runtime (cadr input))))
                         inputs))))))

(define (policy-system-image img)
  (let ((policy (operating-system-build-policy (image-operating-system img))))
    (if (and policy (memq (image-format img) '(disk-image compressed-qcow2)))
        (with-image-policy policy (build-policy-system policy) 'runtime
          ;; The upstream entry point calls its private disk-image procedure
          ;; directly in compiled code, so intercept the public entry point.
          (let* ((os (operating-system-for-image img))
                 (image* ((@@ (gnu system image) image-with-os*) img os))
                 (bootcfg (operating-system-bootcfg os))
                 (bootloader (boot:bootloader-configuration-bootloader
                              (operating-system-bootloader os))))
            (policy-system-disk-image
             image* #:bootcfg bootcfg #:bootloader bootloader
             #:register-closures? ((@@ (gnu system image) has-guix-service-type?) os)
             #:inputs `(("system" ,os) ("bootcfg" ,bootcfg)))))
        (original-system-image img))))

(module-set! (resolve-module '(gnu system image)) 'system-image policy-system-image)
