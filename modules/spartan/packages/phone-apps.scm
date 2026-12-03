;;; Optional phone applications, reusing Guix's upstream sources and recipes.
;;; SPDX-License-Identifier: GPL-3.0-or-later

(define-module (spartan packages phone-apps)
  #:use-module ((gnu packages gnome) #:select (calls gnome-contacts))
  #:use-module ((gnu packages messaging) #:select (chatty purple-mm-sms))
  #:use-module ((gnu packages xorg) #:select (xvfb-run-for-tests))
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (spartan packages mobile-broadband)
  #:use-module ((spartan packages phosh) #:select (feedbackd-next))
  #:export (chatty-mobile calls-mobile)
  ;; Contacts needs no mobile-specific changes.  Re-export the original package
  ;; so a host can select all three applications from this module.
  #:re-export (gnome-contacts))

(define (with-managed-test-display base)
  ;; The inherited pre-check phases leave Xvfb running with the build log open
  ;; on builders without PID namespaces.  xvfb-run owns the display's lifetime
  ;; on both test success and failure, and avoids a fixed display-number clash.
  (package
    (inherit base)
    (native-inputs
     (modify-inputs (package-native-inputs base)
       (append xvfb-run-for-tests)))
    (arguments
     (substitute-keyword-arguments (package-arguments base)
       ((#:phases phases)
        #~(modify-phases #$phases
            (replace 'pre-check
              (lambda* (#:key tests? #:allow-other-keys)
                (when tests?
                  (setenv "HOME" (getcwd))
                  (let ((runtime (string-append (getcwd) "/test-runtime")))
                    (mkdir runtime #o700)
                    (setenv "XDG_RUNTIME_DIR" runtime)))))
            (replace 'check
              (lambda* (#:key tests? test-options parallel-tests? #:allow-other-keys)
                (when tests?
                  (setenv "MESON_TESTTHREADS"
                          (if parallel-tests? (number->string (parallel-job-count)) "1"))
                  ;; Preserve the standard Meson test options and timeout policy.
                  (apply invoke "xvfb-run" "-a" "meson" "test"
                         "--print-errorlogs" "-t" "0" test-options))))))))))

(define purple-mm-sms-mobile
  (package
    (inherit purple-mm-sms)
    (name "purple-mm-sms-mobile")
    (inputs
     (modify-inputs (package-inputs purple-mm-sms)
       (replace "modem-manager" modem-manager-next)))))

(define chatty-mobile
  (package
    (inherit (with-managed-test-display chatty))
    (name "chatty-mobile")
    (inputs
     (modify-inputs (package-inputs chatty)
       (replace "feedbackd" feedbackd-next)
       (replace "modem-manager" modem-manager-next)
       (replace "purple-mm-sms" purple-mm-sms-mobile)))))

(define calls-mobile
  (package
    (inherit (with-managed-test-display calls))
    (name "calls-mobile")
    (inputs
     (modify-inputs (package-inputs calls)
       (replace "feedbackd" feedbackd-next)
       (replace "modem-manager" modem-manager-next)))))
