(use-modules (gnu system)
             (gnu system images pinephone)
             (gnu system keyboard)
             (gnu packages python)
             (gnu packages xdisorg)
             (gnu packages xorg)
             (guix gexp))

(define layout (operating-system-keyboard-layout pinephone-barebones-os))

(computed-file
 "pinephone-keyboard-check"
 #~(begin
     (mkdir #$output)
     (setenv "XKB_CONFIG_ROOT" #$(file-append xkeyboard-config "/share/X11/xkb"))
     (unless (zero? (system* #$(file-append python "/bin/python3")
                            #$(local-file "pinephone-keyboard-check.py")
                            #$(file-append libxkbcommon "/lib/libxkbcommon.so.0")
                            #$(keyboard-layout-model layout)
                            #$(string-join (keyboard-layout-options layout) ",")))
       (error "PinePhone keyboard symbol check failed"))
     (call-with-output-file (string-append #$output "/result")
       (lambda (port) (display "PinePhone AltGr symbols passed.\n" port)))))
