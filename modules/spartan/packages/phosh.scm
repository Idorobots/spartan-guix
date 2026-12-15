;;; Adapted from shegeley/x-files, src/x-files/packages/phosh.scm,
;;; revision b0817cbd3cba5b5ed4e1bb75e3d448f8e364453c (GPL-3.0).
;;; https://github.com/shegeley/x-files
;;; Changes: share the modem packages, retain Guix's Meson configuration and
;;; cross-build handling, forbid downloads, and wrap the runtime environment.
;;; SPDX-License-Identifier: GPL-3.0-only

(define-module (spartan packages phosh)
  #:use-module (gnu packages)
  #:use-module ((gnu packages admin) #:select (libseat))
  #:use-module (gnu packages freedesktop)
  #:use-module (gnu packages fribidi)
  #:use-module (gnu packages gettext)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages gnome)
  #:use-module (gnu packages gtk)
  #:use-module (gnu packages gstreamer)
  #:use-module (gnu packages hunspell)
  #:use-module (gnu packages linux)
  #:use-module (gnu packages pciutils)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages polkit)
  #:use-module (gnu packages pulseaudio)
  #:use-module (gnu packages python)
  #:use-module (gnu packages serialization)
  #:use-module (gnu packages telephony)
  #:use-module (gnu packages wm)
  #:use-module (gnu packages xorg)
  #:use-module (gnu packages xdisorg)
  #:use-module (guix build-system meson)
  #:use-module (guix build-system copy)
  #:use-module (guix build-system gnu)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module (guix git-download)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages mobile-broadband)
  #:export (phosh phosh-locked phosh-osk-stevia phoc phosh-session-manager qrcodegen
            gmobile-next feedbackd-next gardenhostd-with-chassis
            polkit-next phosh-mobile-settings cellbroadcastd))

(define qrcodegen
  (package
    (name "qrcodegen")
    (version "1.8.0")
    (source
     (origin
       (method url-fetch)
       (uri (string-append "https://codeload.github.com/nayuki/QR-Code-generator/tar.gz/refs/tags/v"
                           version))
       (file-name (string-append name "-" version ".tar.gz"))
       (sha256 (base32 "0q5f6iywzi8hzvpjnzd5rymkkqaz5pa77x7a5sa1qlkg7p9s9h1f"))))
    (build-system gnu-build-system)
    (arguments
     (list
      #:make-flags #~(list (string-append "CC=" #$(cc-for-target))
                          (string-append "AR=" #$(ar-for-target))
                          "CFLAGS=-O2 -fPIC -std=c99")
      #:phases
      #~(modify-phases %standard-phases
          (replace 'configure (lambda _ (chdir "c")))
          (replace 'check
            (lambda* (#:key tests? target #:allow-other-keys)
              (when (and tests? (not target)) (invoke "./qrcodegen-test"))))
          (replace 'install
            (lambda _
              (let ((lib (string-append #$output "/lib"))
                    (include (string-append #$output "/include")))
                (install-file "libqrcodegen.a" lib)
                (install-file "qrcodegen.h" include)
                (install-file "Readme.markdown" (string-append #$output "/share/doc/qrcodegen"))
                (mkdir-p (string-append lib "/pkgconfig"))
                (call-with-output-file (string-append lib "/pkgconfig/qrcodegen.pc")
                  (lambda (port)
                    (format port "Name: qrcodegen~%Description: QR Code generator (C)~%Version: ~a~%Libs: -L~a -lqrcodegen~%Cflags: -I~a~%"
                            #$version lib include)))))))))
    (home-page "https://www.nayuki.io/page/qr-code-generator-library")
    (synopsis "QR Code generation library in C")
    (description "Nayuki's QR Code generator produces QR matrices, including
error correction.  This package provides the C library used by Phosh's Wi-Fi
hotspot quick setting.")
    (license license:expat)))

(define phosh-session-manager
  ;; Guix's current gnome-session is a Shepherd reimplementation without
  ;; --session or .session-file support.  Phosh needs the legacy protocol.
  (package
    (name "phosh-session-manager")
    (version "46.0")
    (source
     (origin
       (method url-fetch)
       (uri (string-append "mirror://gnome/sources/gnome-session/46/gnome-session-"
                           version ".tar.xz"))
       (sha256 (base32 "0m4sgfzpkrhpy9bpmjiig3h8sypsmdl25zlil7hw82q9yr565qf6"))
       (patches (search-patches "gnome-session-support-elogind.patch"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:glib-or-gtk? #t
      #:configure-flags
      #~(list "--libdir=lib" "-Ddocbook=false" "-Dman=false"
              (string-append "-Dsystemduserunitdir=" #$output "/lib/systemd/user"))
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'use-elogind
            (lambda _
              (substitute* "gnome-session/gsm-systemd.c"
                ;; Elogind 257 retains /run/systemd/seats for compatibility.
                (("systemd/sd-login.h") "elogind/sd-login.h"))))
          (add-after 'install 'remove-systemd-units
            (lambda _
              (delete-file-recursively (string-append #$output "/lib/systemd")))))))
    (native-inputs (list gettext-minimal `(,glib "bin") pkg-config))
    (inputs (list elogind glib gnome-desktop gtk+ json-glib libice libsm libx11 xtrans))
    (home-page "https://gitlab.gnome.org/GNOME/gnome-session")
    (synopsis "Legacy GNOME session protocol for Phosh")
    (description
     "This GNOME session manager supports Phosh's session definitions and
client registration, using elogind rather than systemd.  It is an optional
Phosh runtime dependency, independent of the headless PinePhone system.")
    (license license:gpl2+)))

(define polkit-next
  (package
    (inherit polkit)
    (name "polkit-next")
    (version "126")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://github.com/polkit-org/polkit")
             (commit version)))
       (file-name (git-file-name "polkit" version))
       (sha256 (base32 "1byjg0d4zv1i55hpl26j47y0m5wqfx7ysdb6n9433r7azxds0ak5"))
       (modules '((guix build utils)))
       (snippet
        '(begin
           ;; Installation goes below the store prefix, but Guix assembles
           ;; the system's actions AND rules under /etc/polkit-1 at runtime.
           (substitute* "src/polkitbackend/meson.build"
             (("'-DPACKAGE_SYSCONF_DIR=.*,")
              "'-DPACKAGE_SYSCONF_DIR=\"/etc\"',"))
           (substitute* "src/polkitbackend/polkitbackendinteractiveauthority.c"
             (("PACKAGE_DATA_DIR \"/polkit-1/actions\"")
              "PACKAGE_SYSCONF_DIR \"/polkit-1/actions\""))
           (substitute* "meson.build"
             (("pk_sysconfdir = get_option\\('sysconfdir'\\)")
              "pk_sysconfdir = get_option('prefix') / 'etc'")
             (("config_data.set\\('HAVE_LIBSYSTEMD', enable_logind\\)")
              "config_data.set('HAVE_LIBSYSTEMD', session_tracking == 'logind')")
             (("systemdsystemunitdir = '/usr/lib/systemd/system'")
              "systemdsystemunitdir = pk_prefix / 'lib/systemd/system'")
             (("sysusers_dir = '/usr/lib/sysusers.d'")
              "sysusers_dir = pk_prefix / 'lib/sysusers.d'")
             (("tmpfiles_dir = '/usr/lib/tmpfiles.d'")
              "tmpfiles_dir = pk_prefix / 'lib/tmpfiles.d'"))
           (substitute* "src/polkitagent/polkitagentsession.c"
             (("PACKAGE_PREFIX \"/lib/polkit-1/polkit-agent-helper-1\"")
              "\"/run/setuid-programs/polkit-agent-helper-1\""))))))
    (arguments
     (substitute-keyword-arguments (package-arguments polkit)
       ((#:configure-flags flags #~'())
        #~(cons* "--libdir=lib" "-Dsession_tracking=elogind" "-Dgettext=true"
                 (delete "-Dsession_tracking=libelogind" #$flags)))
       ((#:phases phases)
        #~(modify-phases #$phases
            (replace 'patch-bash
              (lambda _
                (substitute* (list "../source/test/data/etc/passwd"
                                   "../source/test/data/etc/polkit-1/rules.d/10-testing.rules")
                  (("/bin/(bash|false|true)" _ command) (which command)))))))))))

(define gmobile-next
  (package
    (inherit gmobile)
    (name "gmobile-next")
    (version "0.7.5")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.gnome.org/World/Phosh/gmobile")
             (commit (string-append "v" version))))
       (file-name (git-file-name "gmobile" version))
       (sha256 (base32 "1rwlpb1pcir7cc8xzg2xchwsf5yw4zxmrb98pjw6lsnppdzd4m09"))))
    (arguments
     (substitute-keyword-arguments (package-arguments gmobile)
       ((#:configure-flags flags #~'()) #~(cons "--libdir=lib" #$flags))))
    (native-inputs
     (list `(,glib "bin") gobject-introspection pkg-config vala))))

(define feedbackd-next
  (package
    (inherit feedbackd)
    (name "feedbackd-next")
    (version "0.8.11")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.freedesktop.org/feedbackd/feedbackd")
             (commit (string-append "v" version))))
       (file-name (git-file-name "feedbackd" version))
       (sha256 (base32 "1cnxycjbwpr75r1cmjwp5qcl2s53kvvahy3mlnkdfb8gi6p8589g"))
       (snippet #~(begin
                    (use-modules (guix build utils))
                    (delete-file-recursively "subprojects")))))
    (arguments
     (substitute-keyword-arguments (package-arguments feedbackd)
       ((#:configure-flags flags #~'()) #~(cons "--libdir=lib" #$flags))
       ((#:phases phases)
        #~(modify-phases #$phases
            (add-after 'unpack 'locate-led-helper
              (lambda _
                ;; Upstream installs this rule verbatim, not through Meson
                ;; substitution. udev must run the helper from this package.
                (substitute* "data/72-feedbackd.rules"
                  (("/usr/libexec/fbd-ledctrl")
                   (string-append #$output "/libexec/fbd-ledctrl")))))))))
    (inputs (list dbus gmobile-next gsound json-glib libgudev))))

(define gardenhostd-with-chassis
  ;; GSD uses hostname1.Chassis to select its handset/tablet power behavior.
  ;; Gardenhostd 1.1 implements hostname properties but omits this property.
  (package
    (inherit gardenhostd)
    (source
     (origin
       (inherit (package-source gardenhostd))
       (patches
        (append (origin-patches (package-source gardenhostd))
                (list (local-file
                       (canonicalize-path
                        (search-path %load-path
                                     "spartan/patches/gardenhostd-chassis.patch"))))))))))

(define gvdb-source
  (origin
    (method git-fetch)
    (uri (git-reference
          (url "https://gitlab.gnome.org/GNOME/gvdb.git")
          (commit "4758f6fb7f889e074e13df3f914328f3eecb1fd3")))
    (file-name "gvdb-checkout")
    (sha256 (base32 "129ln7rldafdkcf2kxdazckyp3xzxnk0xw33l2kzfc3bz4fahsp2"))))

(define wlroots-for-phoc-source
  (origin
    (method git-fetch)
    (uri (git-reference
          (url "https://gitlab.freedesktop.org/wlroots/wlroots.git")
          (commit "0.20.2")))
    (file-name "wlroots-for-phoc-checkout")
    (sha256 (base32 "15jizs8487pq8mi06rn2jvwds5734dnjnh4yvg8sz9yqzjd35mjm"))))

(define phoc-mutter-schemas
  ;; Phoc reads Mutter keybindings when a virtual keyboard connects.  Select
  ;; only architecture-independent schema data, not another compositor.
  (package
    (name "phoc-mutter-schemas")
    (version (package-version mutter))
    (source #f)
    (build-system copy-build-system)
    (arguments
     (list #:install-plan
           #~'((#+(file-append mutter "/share/glib-2.0/schemas")
                "share/glib-2.0/schemas"))
           #:phases #~(modify-phases %standard-phases (delete 'unpack))))
    (home-page (package-home-page mutter))
    (synopsis "Mutter keybinding schemas used by Phoc")
    (description "This package supplies the Mutter GSettings schemas read by
Phoc when processing keyboard input.")
    (license (package-license mutter))))

(define phoc
  (package
    (name "phoc")
    (version "0.57.0")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.gnome.org/World/Phosh/phoc")
             (commit (string-append "v" version))))
       (file-name (git-file-name name version))
       (sha256 (base32 "1sl05qyq2pvmvhhgsshnqkdh0mk0q20mvbii7m4qk72nzb251x0c"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:glib-or-gtk? #t
      ;; The compositor tests require a Wayland display and GPU/seat access.
      #:tests? #f
      #:configure-flags
      #~(list "--libdir=lib" "--wrap-mode=nodownload" "-Dembed-wlroots=enabled"
              "-Dxwayland=disabled" "-Dtests=false" "-Dman=false")
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'prepare-subprojects
            (lambda _
              (copy-recursively #+gvdb-source "subprojects/gvdb")
              (copy-recursively #+wlroots-for-phoc-source "subprojects/wlroots-0.20.x")
              (with-directory-excursion "subprojects/wlroots-0.20.x"
                (invoke "patch" "-p1" "-i"
                        "../../subprojects/packagefiles/wlroots/0001-Revert-layer-shell-error-on-0-dimension-without-anch.patch"))
              (substitute* "src/server.c" (("/bin/sh") (which "sh")))
              ;; Lima provides GLES2; Vulkan is unnecessary on the A64.
              (substitute* "meson.build"
                (("'renderers=gles2,vulkan'") "'renderers=gles2'"))
              ;; This uninstalled diagnostic requires newer Linux UAPI headers.
              (substitute* "examples/meson.build"
                (("'wlls',") "'wlls', build_by_default: false,")))))))
    (native-inputs
     (list gettext-minimal `(,glib "bin") gobject-introspection
           hwdata pkg-config python wayland-protocols))
    (inputs
     (list elogind gmobile-next gnome-desktop gsettings-desktop-schemas phoc-mutter-schemas
           libdisplay-info libliftoff libdrm libinput libseat libxkbcommon
           mesa pixman wayland xcb-util-renderutil xcb-util-wm))
    (synopsis "Wayland compositor for mobile phones")
    (description
     "Phoc is a wlroots-based Wayland compositor for mobile phones, used by
the Phosh shell.  It supports hardware-accelerated GLES2 rendering.")
    (home-page "https://gitlab.gnome.org/World/Phosh/phoc")
    (license license:gpl3+)))

(define phosh-osk-stevia
  (package
    (name "phosh-osk-stevia")
    (version "0.58.0")
    (source
     (origin
       (method url-fetch)
       (uri (string-append "https://gitlab.gnome.org/World/Phosh/stevia/-/archive/v"
                           version "/stevia-v" version ".tar.gz"))
       (sha256 (base32 "0kg3vxyrdfn4j9r8j55c9vxz1wjwjnkk3wcghzs2rzxvkfp20qdq"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:glib-or-gtk? #t
      #:configure-flags #~(list "--wrap-mode=nodownload" "-Dman=false" "-Dgtk_doc=false")
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'find-completion-dictionary
            (lambda _
              (substitute* "src/completers/meson.build"
                (("datadir / 'hunspell'")
                 (string-append "'" #$(file-append hunspell-dict-en-us "/share/hunspell") "'")))))
          (add-before 'check 'prepare-test-environment
            (lambda _
              (setenv "HOME" (getcwd))
              (setenv "XDG_RUNTIME_DIR" (string-append (getcwd) "/test-runtime"))
              (mkdir (getenv "XDG_RUNTIME_DIR") #o700)))
          (replace 'check
            (lambda* (#:key tests? test-options #:allow-other-keys)
              (when tests?
                (apply invoke "dbus-run-session" "--" "xvfb-run" "-a"
                       "meson" "test" "--print-errorlogs" test-options))))
          (add-after 'glib-or-gtk-wrap 'wrap-pixbuf-loaders
            (lambda _
              (wrap-program (string-append #$output "/bin/phosh-osk-stevia")
                `("GDK_PIXBUF_MODULE_FILE" =
                  (,(string-append #$output "/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache")))))))))
    (native-inputs
     (list desktop-file-utils gettext-minimal `(,glib "bin") pkg-config
           wayland-protocols xvfb-run-for-tests))
    (inputs
     (list adwaita-icon-theme hicolor-icon-theme librsvg
           dbus dconf elogind feedbackd-next gmobile-next gnome-desktop
           gsettings-desktop-schemas gtk+ hunspell hunspell-dict-en-us json-glib
           libhandy libxkbcommon wayland))
    (home-page "https://gitlab.gnome.org/World/Phosh/stevia")
    (synopsis "On-screen keyboard integrated with Phosh")
    (description
     "Stevia provides Phosh's OSK D-Bus interface, touch keyboard layouts and
hardware-keyboard detection.  Automatic activation can be suppressed while
retaining manual activation through the shell or D-Bus.")
    (license license:gpl3+)))

(define gvc-source
  (origin
    (method git-fetch)
    (uri (git-reference
          (url "https://gitlab.gnome.org/GNOME/libgnome-volume-control.git")
          (commit "d2442f455844e5292cb4a74ffc66ecc8d7595a9f")))
    (file-name "gvc-checkout")
    (sha256 (base32 "16rpb6iygdlwrkknp35k8lls66hv655rhsqp86pzk6zvavizhjfp"))))

(define libcall-ui-source
  (origin
    (method git-fetch)
    (uri (git-reference
          (url "https://gitlab.gnome.org/World/Phosh/libcall-ui")
          (commit "v0.1.5")))
    (file-name "libcall-ui-for-phosh-checkout")
    (sha256 (base32 "0zj6jrm21djsqn56rydryxys10wqxp6y4zskwx52nxjr4k0r6m72"))))

(define phosh-shell-schemas
  ;; Phosh uses org.gnome.shell settings, but installing GNOME Shell itself
  ;; would also install its autostart entry alongside our compositor.
  (package
    (name "phosh-shell-schemas")
    (version (package-version gnome-shell))
    (source #f)
    (build-system copy-build-system)
    (arguments
     (list #:install-plan
           #~'((#+(file-append gnome-shell "/share/glib-2.0/schemas")
                "share/glib-2.0/schemas"))
           #:phases #~(modify-phases %standard-phases (delete 'unpack))))
    (home-page (package-home-page gnome-shell))
    (synopsis "GNOME Shell settings schemas used by Phosh")
    (description "This package selects the upstream GNOME Shell settings
schemas for Phosh without installing the GNOME Shell session or executable.")
    (license (package-license gnome-shell))))

(define phosh
  (package
    (name "phosh")
    (version "0.58.0")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.gnome.org/World/Phosh/phosh")
             (commit (string-append "v" version))))
       (file-name (git-file-name name version))
        (sha256 (base32 "0rbymywn133awmwhnhwkjszf685g6h63brkqwxzc57i60wj3g8zn"))
        (patches
         (list (local-file
                (canonicalize-path
                 (search-path %load-path "spartan/patches/phosh-external-settings-panels.patch")))))))
    (build-system meson-build-system)
    (arguments
     (list
      #:glib-or-gtk? #t
      ;; Shell integration tests need a compositor and a session D-Bus.
      #:tests? #f
      #:configure-flags
      #~(list "--libdir=lib" "--wrap-mode=nodownload" "-Dtests=false" "-Dman=false"
              "-Dlockscreen-plugins=false" "-Dquick-setting-plugins=true"
              "-Dstatus-icon-plugins=false"
              (string-append "-Dcompositor="
                             (search-input-file %build-inputs "/bin/phoc")))
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'prepare-subprojects
            (lambda* (#:key inputs #:allow-other-keys)
              (copy-recursively #+gvc-source "subprojects/gvc")
              (copy-recursively #+libcall-ui-source "subprojects/libcall-ui")
              ;; A physical keyboard is supported without requiring a separate
              ;; on-screen keyboard daemon to register with the session manager.
              (substitute* "data/meson.build"
                (("  'sm.puri.OSK0',") ""))
              (substitute* "data/phosh-session.in"
                (("@bindir@/phoc") (search-input-file inputs "/bin/phoc"))
                (("PHOSH_SESSION_BIN:-gnome-session")
                 (string-append "PHOSH_SESSION_BIN:-"
                                #$(file-append phosh-session-manager
                                               "/libexec/gnome-session-binary"))))))
          (add-after 'glib-or-gtk-wrap 'wrap-pixbuf-loaders
            (lambda _
              ;; Make the generated SVG loader cache available even when
              ;; launched directly by greetd rather than through guix shell.
              (for-each
               (lambda (program)
                 (wrap-program (string-append #$output program)
                   `("GDK_PIXBUF_MODULE_FILE" =
                     (,(string-append #$output "/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache")))))
               '("/libexec/phosh" "/bin/phosh-session")))))))
    (native-inputs
     (list gcr-3 gettext-minimal `(,glib "bin") `(,gtk+ "bin")
           gobject-introspection pkg-config wayland-protocols))
    (inputs
     (list adwaita-icon-theme hicolor-icon-theme librsvg libadwaita
           qrcodegen appstream elogind evince evolution-data-server feedbackd-next
           fribidi gmobile-next gnome-bluetooth gnome-desktop gtk+ libgudev
           libhandy libcallaudio libsecret libsoup linux-pam modem-manager-next
           network-manager phoc polkit-next pulseaudio upower wayland))
    (propagated-inputs
     (list gsettings-desktop-schemas phosh-session-manager gnome-settings-daemon
           phosh-shell-schemas))
    (synopsis "Wayland shell for mobile devices")
    (description
     "Phosh is a touch-friendly graphical shell based on GNOME technologies,
with a lock screen, notifications and adaptive application support.  It runs
on the Phoc compositor.  Install a session service separately to start it.")
    (home-page "https://gitlab.gnome.org/World/Phosh/phosh")
    (license license:gpl3+)))

(define libcellbroadcast
  (package
    (name "libcellbroadcast")
    (version "0.0.2")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.freedesktop.org/devrtz/cellbroadcastd.git")
             (commit (string-append "v" version))))
       (file-name (git-file-name name version))
       (sha256 (base32 "1mjvdn2nwjwy751kky7jml1idilsz2sp3d3jvkn5mcbq5sh4rkxf"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:configure-flags #~(list "--libdir=lib" "--wrap-mode=nodownload"
                                "-Ddaemon=false" "-Dintrospection=disabled")
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'prepare-subprojects
            (lambda _
              (copy-recursively #+gvdb-source "subprojects/gvdb")
              ;; Upstream assumes daemon tests are always built.  Keep the
              ;; library's init test without enabling the optional daemon.
              (substitute* "tests/meson.build"
                (("cbd_test_sources =") "if get_option('daemon')\ncbd_test_sources =")
                (("test = 'lcb-init'") "endif\n\ntest = 'lcb-init'")))))))
    (native-inputs (list gettext-minimal `(,glib "bin") pkg-config dbus))
    (inputs (list gmobile-next mobile-broadband-provider-info modem-manager-next))
    (home-page "https://gitlab.freedesktop.org/devrtz/cellbroadcastd")
    (synopsis "Cell broadcast message library")
    (description "This library exposes cell broadcast messages and preferences
to mobile applications.  This package does not install or start the daemon.")
    (license license:gpl3+)))

(define cellbroadcastd
  ;; The settings panel is only a client. Keep reception running throughout
  ;; the graphical session, including before the panel has ever been opened.
  (package
    (inherit libcellbroadcast)
    (name "cellbroadcastd")
    (arguments
     (substitute-keyword-arguments (package-arguments libcellbroadcast)
       ((#:glib-or-gtk? _ #f) #t)
       ((#:configure-flags flags)
        #~(cons "-Ddaemon=true" (delete "-Ddaemon=false" #$flags)))))
    (synopsis "Receive and store cellular emergency alerts")
    (description "This package includes the cell broadcast daemon and its
session D-Bus interface for receiving and storing emergency alerts through
ModemManager. Start it with the graphical session to receive alerts even when
the settings panel has not been opened.")))

(define phosh-mobile-settings
  (package
    (name "phosh-mobile-settings")
    (version "0.58.0")
    (source
     (origin
       (method git-fetch)
       (uri (git-reference
             (url "https://gitlab.gnome.org/World/Phosh/phosh-mobile-settings")
             (commit (string-append "v" version))))
       (file-name (git-file-name name version))
       (sha256 (base32 "1nhvkhxv9l4xlb6gmhx07nzsqsfvv5zmp8dmr60wnyfkl9j61qbi"))))
    (build-system meson-build-system)
    (arguments
     (list
      #:glib-or-gtk? #t
      #:configure-flags
      #~(list "--libdir=lib" "--wrap-mode=nodownload" "-Dgcc-panels=false"
              "-Dgcc-po=false" "-Dintrospection=false")
      ;; Keep package checks to upstream's quick unit suite.  Compositor/D-Bus
      ;; activation is a local sanity check, not another CI prerequisite.
      #:test-options #~(list "--suite" "unit")
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'prepare-subprojects
            (lambda _
              (copy-recursively #+gvc-source "subprojects/gvc")
              (substitute* "meson.build"
                (("datadir / 'phosh-osk-stevia' / 'layouts.json'")
                 (string-append "'" #$(file-append phosh-osk-stevia
                                                  "/share/phosh-osk-stevia/layouts.json") "'"))
                (("datadir / 'phosh-osk-stevia' / 'completers'")
                 (string-append "'" #$(file-append phosh-osk-stevia
                                                  "/share/phosh-osk-stevia/completers") "'"))
                (("datadir / 'phosh' / 'plugins' / 'icons'")
                 (string-append "'" #$(file-append phosh "/share/phosh/plugins/icons") "'"))
                (("gtk_update_icon_cache: true") "gtk_update_icon_cache: false")
                (("update_desktop_database: true") "update_desktop_database: false"))))
          (replace 'check
            (lambda* (#:key tests? test-options #:allow-other-keys)
              (when tests?
                (setenv "HOME" (getcwd))
                (setenv "GSETTINGS_BACKEND" "memory")
                (apply invoke "xvfb-run" "-a" "dbus-run-session" "--"
                       "meson" "test" "--print-errorlogs" test-options))))
          (add-after 'glib-or-gtk-wrap 'wrap-gstreamer
            (lambda _
              (wrap-program (string-append #$output "/bin/phosh-mobile-settings")
                `("GST_PLUGIN_SYSTEM_PATH" prefix (,(getenv "GST_PLUGIN_SYSTEM_PATH")))))))))
    (native-inputs
     (list gettext-minimal `(,glib "bin") gobject-introspection pkg-config
           wayland-protocols xvfb-run-for-tests dbus))
    (inputs
     (list accountsservice dconf feedbackd-next glib gmobile-next gnome-desktop
           gstreamer gst-plugins-base gst-plugins-good
           gsound gtk json-glib libadwaita libcellbroadcast
           libportal (list lm-sensors "lib") network-manager phoc phosh phosh-osk-stevia polkit-next
           pulseaudio wayland libyaml))
    (home-page "https://gitlab.gnome.org/World/Phosh/phosh-mobile-settings")
    (synopsis "Mobile settings panels for Phosh")
    (description "Phosh Mobile Settings provides the shell's top-bar, lock-screen,
keyboard, feedback and application preferences, including its D-Bus panel
activation interface.  Standard device panels use the separate GNOME Settings.")
    (license license:gpl3+)))

(define phosh-locked
  ;; Put --locked on the shell itself, not phosh-session (which does not forward
  ;; arguments).  GNOME Session also uses this entry when restarting the shell.
  (package
    (inherit phosh)
    (name "phosh-locked")
    (arguments
     (substitute-keyword-arguments (package-arguments phosh)
       ((#:phases phases)
        #~(modify-phases #$phases
            (add-after 'install 'require-locked-startup
              (lambda _
                (substitute* (string-append #$output
                                            "/share/applications/mobi.phosh.Shell.desktop")
                  (("/libexec/phosh\n") "/libexec/phosh --locked\n"))))))))))
