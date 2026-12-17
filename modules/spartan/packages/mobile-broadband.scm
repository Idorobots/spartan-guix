;;; Adapted from shegeley/x-files, src/x-files/packages/phosh.scm,
;;; revision b0817cbd3cba5b5ed4e1bb75e3d448f8e364453c (GPL-3.0).
;;; https://github.com/shegeley/x-files
;;; Changes: separate the shared modem stack from the optional desktop;
;;; update propagated dependencies as well as ordinary inputs.
;;; SPDX-License-Identifier: GPL-3.0-only

(define-module (spartan packages mobile-broadband)
  #:use-module ((gnu packages dns) #:select (c-ares))
  #:use-module (gnu packages freedesktop)
  #:use-module ((gnu packages glib) #:select (glib))
  #:use-module ((gnu packages gnome) #:select (libsoup-minimal mobile-broadband-provider-info))
  #:use-module ((gnu packages messaging) #:select (libphonenumber))
  #:use-module ((gnu packages pkg-config) #:select (pkg-config))
  #:use-module ((gnu packages protobuf) #:select (protobuf))
  #:use-module (guix build-system meson)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module (guix git-download)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:export (libmbim-next libqmi-next modem-manager-next mmsd-tng))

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

(define mmsd-tng
  (package
    (name "mmsd-tng")
    (version "2.6.4")
    (source
     (origin
       (method url-fetch)
       (uri (string-append "https://gitlab.com/kop316/mmsd/-/archive/"
                           version "/mmsd-" version ".tar.gz"))
       (sha256 (base32 "1v9kwv3q6q9armqmbb5ic0yabrzn6nf6vnbfix6l0r06hg8x8wjp"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'install 'install-dbus-service
            (lambda* (#:key outputs #:allow-other-keys)
              ;; Chatty watches this session-bus name with AUTO_START.  Use
              ;; direct D-Bus activation on Guix rather than a systemd user unit.
              (let* ((out (assoc-ref outputs "out"))
                     (services (string-append out "/share/dbus-1/services")))
                (mkdir-p services)
                (call-with-output-file
                    (string-append services "/org.ofono.mms.service")
                  (lambda (port)
                    (format port "[D-BUS Service]~%Name=org.ofono.mms~%Exec=~a/bin/mmsdtng~%"
                            out)))))))))
    (native-inputs (list pkg-config))
    ;; libphonenumber's public headers include Protobuf headers.
    (inputs (list c-ares glib libphonenumber libsoup-minimal protobuf
                  mobile-broadband-provider-info modem-manager-next))
    (home-page "https://gitlab.com/kop316/mmsd")
    (synopsis "Multimedia messaging daemon for ModemManager")
    (description
     "Mmsd-tng sends and receives MMS messages through ModemManager and exposes
them on the session D-Bus for clients such as Chatty.  It looks up carrier MMS
settings in the mobile broadband provider database and uses an existing cellular
data connection managed by the operating system.")
    (license license:gpl2)))
