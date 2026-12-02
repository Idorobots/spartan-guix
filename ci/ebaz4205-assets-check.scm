(use-modules (gnu packages python) (guix gexp) (spartan packages ebaz4205))

(define assets
  (local-file (dirname (local-file-file (ebaz4205-file "README.org")))
              "ebaz4205-assets" #:recursive? #t))

(computed-file
 "ebaz4205-assets-check"
 #~(begin
     (unless (zero? (system* #$(file-append python "/bin/python3")
                            "-B" #$(ebaz4205-file "verify.py") #$assets))
       (error "EBAZ4205 asset validation failed"))
     (mkdir #$output)))
