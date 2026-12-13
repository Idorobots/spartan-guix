(use-modules (guix build-system)
             (guix packages)
             (spartan packages mozilla)
             (srfi srfi-64))

(test-begin "firefox-bin")
(define runner (test-runner-current))

;; Use the same imported package in both contexts.  Selecting an archive in
;; package-source at module import time silently puts a host binary in an
;; AArch64 package when using --system from an x86-64 build host.
(for-each
 (lambda (system platform)
   (let* ((bag (package->bag firefox-bin system #f #:graft? #f))
          (archive (cadr (assoc "firefox-archive" (bag-build-inputs bag)))))
     (test-equal (string-append system " selects its own upstream binary")
       (string-append "https://archive.mozilla.org/pub/firefox/releases/"
                      (package-version firefox-bin) "/" platform
                      "/en-US/firefox-" (package-version firefox-bin) ".tar.xz")
       (origin-uri archive))
     (test-equal (string-append system " has an architecture-specific store name")
       (string-append "firefox-bin-" (package-version firefox-bin)
                      "-" system ".tar.xz")
       (origin-file-name archive))))
 '("aarch64-linux" "x86_64-linux")
 '("linux-aarch64" "linux-x86_64"))

(test-error "unsupported architectures fail rather than using a host binary" #t
  (package->bag firefox-bin "armhf-linux" #f #:graft? #f))

(test-end "firefox-bin")
(exit (zero? (test-runner-fail-count runner)))
