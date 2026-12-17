;;; SPDX-License-Identifier: GPL-3.0-or-later
(define-module (spartan packages guile-time)
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:export (guile-with-wide-internal-real-time))

(define (guile-with-wide-internal-real-time base)
  "Keep BASE's elapsed real-time counter in 64 bits on 32-bit ARM.
Retain its clock source, units, public C ABI and bootstrap dependencies."
  (package
    (inherit base)
    (location (package-location base))
    (arguments
     (if (target-arm32?)
         (substitute-keyword-arguments (package-arguments base)
           ((#:phases phases #~%standard-phases)
            #~(modify-phases #$phases
                (add-after 'unpack 'widen-internal-real-time
                  (lambda _
                    (invoke "patch" "--batch" "--fuzz=0" "-p1" "-i"
                            #$(local-file
                               (canonicalize-path
                                (search-path %load-path
                                             "spartan/patches/guile-wide-internal-real-time.patch")))))))))
         (package-arguments base)))))
