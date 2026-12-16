;;; Adapted from shegeley/x-files, src/x-files/packages/phosh.scm,
;;; revision b0817cbd3cba5b5ed4e1bb75e3d448f8e364453c (GPL-3.0).
;;; https://github.com/shegeley/x-files
;;; Changes: separate the shared modem stack from the optional desktop;
;;; update propagated dependencies as well as ordinary inputs.
;;; SPDX-License-Identifier: GPL-3.0-only

(define-module (spartan packages mobile-broadband)
  #:use-module (gnu packages freedesktop)
  #:use-module (guix gexp)
  #:use-module (guix git-download)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:export (libmbim-next libqmi-next modem-manager-next))

(define libmbim-next
  (package
    (inherit libmbim)
    (name "libmbim-next")
    (version "1.34.0")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.freedesktop.org/mobile-broadband/libmbim")
             (commit version)))
       (file-name (git-file-name "libmbim" version))
       (sha256 (base32 "1qbsly3cxxsfy9xsshf36k1276ipwf26mj5zxipp3qaaards651n"))))
    (arguments
     (substitute-keyword-arguments (package-arguments libmbim)
       ((#:configure-flags flags #~'()) #~(cons "--libdir=lib" #$flags))))))

(define libqmi-next
  (package
    (inherit libqmi)
    (name "libqmi-next")
    (version "1.38.0")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.freedesktop.org/mobile-broadband/libqmi")
             (commit version)))
       (file-name (git-file-name "libqmi" version))
       (sha256 (base32 "0k24slycvk1wg5hzxiyysk2azppfbgp842d1zxrfh9lmf9zcv5kc"))))
    (arguments
     (substitute-keyword-arguments (package-arguments libqmi)
       ((#:configure-flags flags #~'()) #~(cons "--libdir=lib" #$flags))))
    (propagated-inputs
     (modify-inputs (package-propagated-inputs libqmi)
       (replace "libmbim" libmbim-next)))))

(define modem-manager-next
  (package
    (inherit modem-manager)
    (name "modem-manager-next")
    ;; cellbroadcastd excludes 1.24.x because that series lacks complete
    ;; SetChannels/QMI cell-broadcast support.  1.25.95 includes both and
    ;; requires libqmi >= 1.37.95 (libqmi-next is 1.38.0).
    (version "1.25.95")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.freedesktop.org/mobile-broadband/ModemManager")
             (commit "61e2f69d489eceb51c0ac21c2989c18c3f00f734")))
       (file-name (git-file-name "ModemManager" version))
       (sha256 (base32 "1yyqrcdax7bkjs8jmra9a4ah48k2acr0r5jcnzm289rf74nzs9n7"))))
    (arguments
     (substitute-keyword-arguments (package-arguments modem-manager)
       ((#:configure-flags flags #~'()) #~(cons "--libdir=lib" #$flags))))
    (inputs
     (modify-inputs (package-inputs modem-manager)
       (replace "libmbim" libmbim-next)
       (replace "libqmi" libqmi-next)))))
