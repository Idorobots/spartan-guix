(use-modules (gnu packages python) (guix gexp) (spartan packages mozilla))

(computed-file
 "firefox-mobile-check"
 #~(begin
     (mkdir #$output)
     (setenv "XDG_RUNTIME_DIR" (getcwd))
     (unless (zero? (system* #$(file-append python "/bin/python3")
                            #$(local-file "firefox-mobile-check.py")
                            #$(file-append firefox-mobile "/bin/firefox")))
       (error "Installed mobile Firefox check failed"))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "Persistent mobile Firefox passed.\n" port)))))
