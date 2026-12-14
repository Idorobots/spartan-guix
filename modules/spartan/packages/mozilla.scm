;;; SPDX-License-Identifier: GPL-3.0-or-later

(define-module (spartan packages mozilla)
  #:use-module (gnu packages base)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages curl)
  #:use-module (gnu packages elf)
  #:use-module (gnu packages fontutils)
  #:use-module (gnu packages freedesktop)
  #:use-module (gnu packages gcc)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages glib)
  #:use-module ((gnu packages gnome) #:select (libnotify))
  #:use-module (gnu packages gtk)
  #:use-module (gnu packages kerberos)
  #:use-module (gnu packages linux)
  #:use-module (gnu packages pciutils)
  #:use-module (gnu packages pulseaudio)
  #:use-module (gnu packages python)
  #:use-module (gnu packages video)
  #:use-module (gnu packages xdisorg)
  #:use-module (gnu packages xorg)
  #:use-module (guix build-system copy)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (ice-9 match)
  #:use-module ((nonguix licenses) #:prefix license:))

(define patchelf-for-firefox
  ;; Firefox's relrhack loader reads relocation data at its original offset.
  ;; Ordinary patchelf can overwrite that data when moving ELF sections.  Keep
  ;; the pinned Guix tool, with the upstream fix used by Nixpkgs' firefox-bin.
  (package
    (inherit patchelf)
    (name "patchelf-for-firefox")
    (source
     (origin
       (inherit (package-source patchelf))
       (patches
        (append (origin-patches (package-source patchelf))
                (list
                 (origin
                   (method url-fetch)
                   (uri (string-append
                         "https://github.com/NixOS/patchelf/commit/"
                         "917ea45b79de04f69059f42a8e2621f7caeae1c9.patch"))
                   (sha256
                    (base32
                     "08jg9ljba5ai44sby94snqaqdr5zzxraxb8jydiqldmzs6s7jbzi"))))))))))

(define (firefox-release version system)
  (let ((platform (match system
                    ("aarch64-linux" "linux-aarch64")
                    ("x86_64-linux" "linux-x86_64")
                    (_ (error "No upstream Firefox binary for system" system)))))
    (origin
      (method url-fetch)
      (uri (string-append "https://archive.mozilla.org/pub/firefox/releases/"
                          version "/" platform "/en-US/firefox-"
                          version ".tar.xz"))
      (file-name (string-append "firefox-bin-" version "-" system ".tar.xz"))
      ;; Both archives were checked against Mozilla's release SHA512SUMS.
      (sha256
       (base32
        (match system
          ("aarch64-linux"
           "1zq39njnm4sksxxxixsidnjd4bnyf0ri7i1xwrawq7rnpzfqdfik")
          ("x86_64-linux"
           "00vwfjhva850wf8il33cqzpih7nc7wf73z0bd1wycaialjr1bl1w")))))))

(define-public firefox-bin
  (package
    (name "firefox-bin")
    (version "162.0")
    ;; Unlike source, native-inputs is thunked: select the release when lowering
    ;; for --system, not when this module is first imported on the build host.
    (source #f)
    (build-system copy-build-system)
    (arguments
     (list
      #:install-plan #~'(("." "lib/firefox"))
      ;; Preserve upstream's packed relocations and other self-relative data.
      #:strip-binaries? #f
      #:phases
      #~(modify-phases %standard-phases
          (replace 'unpack
            (lambda* (#:key inputs #:allow-other-keys)
              ((assoc-ref %standard-phases 'unpack)
               #:source (assoc-ref inputs "firefox-archive"))))
          (add-after 'install 'patch-binaries
            (lambda* (#:key inputs #:allow-other-keys)
              (let* ((directory (string-append #$output "/lib/firefox"))
                     (interpreter
                      (car (find-files (assoc-ref inputs "glibc")
                                       "^ld-linux.*\\.so")))
                     (runpath
                      (string-join
                       (append
                        (list "$ORIGIN" directory)
                        (map (lambda (label)
                               (string-append (assoc-ref inputs label) "/lib"))
                             '#$(map car (package-inputs this-package))))
                       ":")))
                (for-each
                 (lambda (file)
                   (invoke "patchelf" "--no-clobber-old-sections"
                           "--set-rpath" runpath file)
                   ;; Include subprocess helpers, not just the main launcher.
                   (unless (string-contains (basename file) ".so")
                     (invoke "patchelf" "--no-clobber-old-sections"
                             "--set-interpreter" interpreter file)))
                 (find-files directory
                             (lambda (file stat) (elf-file? file)))))))
          (add-after 'patch-binaries 'install-integration
            (lambda _
              (let* ((directory (string-append #$output "/lib/firefox"))
                     (applications (string-append #$output "/share/applications")))
                ;; The store is immutable; updates come through Guix.
                (mkdir-p (string-append directory "/distribution"))
                (call-with-output-file
                    (string-append directory "/distribution/policies.json")
                  (lambda (port)
                    (display "{\"policies\":{\"DisableAppUpdate\":true}}\n" port)))
                (mkdir-p (string-append #$output "/bin"))
                (symlink (string-append directory "/firefox")
                         (string-append #$output "/bin/firefox"))
                ;; Keep the real launcher's basename: it locates firefox-bin
                ;; relative to /proc/self/exe.  Wrap the profile symlink only.
                 (wrap-program (string-append #$output "/bin/firefox")
                   `("XDG_DATA_DIRS" prefix
                    (,(string-append #$(this-package-input "gtk+") "/share"))))
                (mkdir-p applications)
                (call-with-output-file (string-append applications "/firefox.desktop")
                  (lambda (port)
                    (format port "[Desktop Entry]
Name=Firefox
Comment=Browse the Web
Exec=~a/bin/firefox %U
Icon=firefox
Terminal=false
Type=Application
Categories=Network;WebBrowser;
MimeType=text/html;application/xhtml+xml;x-scheme-handler/http;x-scheme-handler/https;
StartupNotify=true
StartupWMClass=firefox
Actions=new-window;new-private-window;

[Desktop Action new-window]
Name=New Window
Exec=~a/bin/firefox --new-window %U

[Desktop Action new-private-window]
Name=New Private Window
Exec=~a/bin/firefox --private-window %U
" #$output #$output #$output)))
                (for-each
                 (lambda (size)
                   (let ((icons (string-append #$output "/share/icons/hicolor/"
                                               size "x" size "/apps")))
                     (mkdir-p icons)
                     (symlink (string-append directory
                                             "/browser/chrome/icons/default/default"
                                             size ".png")
                              (string-append icons "/firefox.png"))))
                 '("16" "32" "48" "64" "128")))))
          (add-after 'install-integration 'check
            (lambda* (#:key tests? #:allow-other-keys)
              ;; Load libxul and its dependencies on the selected architecture.
              (when tests?
                (setenv "HOME" (getcwd))
                (invoke (string-append #$output "/bin/firefox") "--version")))))))
    (native-inputs
     `(("patchelf" ,patchelf-for-firefox)
       ("firefox-archive" ,(firefox-release (package-version this-package)
                                          (%current-system)))))
    ;; Include dlopen dependencies as well as the ELF NEEDED libraries.  Keep
    ;; Mozilla's bundled NSS/NSPR and codecs together in lib/firefox.
    (inputs
     (list alsa-lib at-spi2-core bash-minimal cairo curl dbus dbus-glib eudev
           ffmpeg fontconfig freetype gdk-pixbuf glib glibc (list gcc "lib")
           gtk+ libglvnd libnotify libva libx11 libxcb libxcomposite libxcursor
           libxdamage libxext libxfixes libxi libxrandr libxrender libxtst mesa
           mit-krb5 pango pciutils pipewire pulseaudio))
    (supported-systems '("aarch64-linux" "x86_64-linux"))
    (home-page "https://www.firefox.com/")
    (synopsis "Mozilla Firefox from upstream's precompiled release")
    (description
     "This package repackages Mozilla's official en-US Firefox release for
GNU/Linux, including AArch64.  It patches the ELF loader and library search
paths for Guix and installs a desktop entry and icons, without compiling
Firefox.  Browser updates are managed through Guix rather than the built-in
updater.")
    (license
     (list license:mpl2.0
           (license:nonfree
             "https://www.mozilla.org/about/legal/terms/firefox/")))))

(define mobile-firefox-styles
  ;; Use the maintained mobile project's CSS without its unrelated browser
  ;; policies, extension downloads or obsolete XPCOM autoconfig loader.
  (package
    (name "mobile-firefox-styles")
    (version "4.3.2")
    (source
     (origin
       (method url-fetch)
       (uri (string-append "https://gitlab.com/postmarketOS/mobile-config-firefox/-/archive/"
                           "5326d1d42a92200d9afbb09fe826a8d7ef41fbc3/"
                           "mobile-config-firefox-5326d1d42a92200d9afbb09fe826a8d7ef41fbc3.tar.gz"))
       (sha256 (base32 "1yzgvczi2zqsal501wa410mvhgdhnnsqgmx67f3kcckmy7i8mhy4"))))
    (build-system copy-build-system)
    (arguments
     (list
      #:phases
      #~(modify-phases %standard-phases
          (replace 'install
            (lambda _
              (use-modules (ice-9 textual-ports))
              (mkdir-p #$output)
              (for-each
               (lambda (name)
                 (call-with-output-file (string-append #$output "/" name ".css")
                   (lambda (port)
                     (for-each
                      (lambda (file)
                        (display (call-with-input-file file get-string-all) port)
                        (newline port))
                      (cons "src/common/header.css"
                            (sort (find-files (string-append "src/" name) "\\.css$")
                                  string<?))))))
               '("userChrome" "userContent")))))))
    (home-page "https://gitlab.com/postmarketOS/mobile-config-firefox")
    (synopsis "Narrow-screen Firefox interface styles")
    (description "CSS from postmarketOS's mobile Firefox configuration adapts
browser chrome, menus and settings pages to narrow touchscreens.")
    (license license:mpl2.0)))

(define-public firefox-mobile
  (package
    (inherit firefox-bin)
    (name "firefox-mobile")
    (arguments
     (substitute-keyword-arguments (package-arguments firefox-bin)
       ((#:phases phases)
        #~(modify-phases #$phases
            (add-after 'install-integration 'mobile-integration
              (lambda _
                (let* ((directory (string-append #$output "/lib/firefox"))
                       (launcher (string-append #$output "/libexec/firefox-mobile")))
                  (mkdir-p (dirname launcher))
                  (copy-file #$(local-file
                                (canonicalize-path
                                 (search-path %load-path "spartan/files/firefox/mobile.py")))
                             launcher)
                  (substitute* launcher
                    (("#!/usr/bin/env python3")
                     (string-append "#!" #$(file-append python-minimal "/bin/python3")))
                    (("@FIREFOX@") (string-append directory "/firefox"))
                    (("@STYLES@") #$mobile-firefox-styles)
                    (("@GTK_SHARE@") #$(file-append gtk+ "/share")))
                  (chmod launcher #o755)
                  (delete-file (string-append #$output "/bin/firefox"))
                  (symlink launcher (string-append #$output "/bin/firefox"))
                  ;; Phosh tracks StartupNotify launches until the application
                  ;; completes the protocol.  This upstream archive can leave
                  ;; that splash covering an already mapped Firefox window.
                  (substitute* (string-append #$output "/share/applications/firefox.desktop")
                    (("StartupNotify=true") "StartupNotify=false"))
                  (call-with-output-file (string-append directory "/distribution/policies.json")
                    (lambda (port)
                      (display "{\"policies\":{\"DisableAppUpdate\":true,\"OverrideFirstRunPage\":\"\",\"OverridePostUpdatePage\":\"\"}}\n" port)))
                  (mkdir-p (string-append directory "/defaults/pref"))
                  (call-with-output-file (string-append directory "/defaults/pref/mobile.js")
                    (lambda (port)
                      (display "// Mobile defaults; user preferences remain editable.
pref(\"toolkit.legacyUserProfileCustomizations.stylesheets\", true);
pref(\"browser.aboutwelcome.enabled\", false);
pref(\"browser.shell.checkDefaultBrowser\", false);
pref(\"browser.tabs.inTitlebar\", 1);
pref(\"apz.allow_zooming\", true);
pref(\"apz.allow_double_tap_zooming\", true);
" port))))))))))
    (synopsis "Firefox with persistent mobile profile and adaptive interface")))
