(use-modules (gnu services)
             (gnu services shepherd)
             (guix build utils)
             (guix derivations)
             (guix gexp)
             (guix monads)
             (guix store)
             (spartan services time)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "last-good-clock")
(define runner (test-runner-current))

(define (extension target)
  (find (lambda (extension)
          (eq? (service-extension-target extension) target))
        (service-type-extensions last-good-clock-service-type)))

(define default (service-type-default-value last-good-clock-service-type))
(define boot-gexp
  ((service-extension-compute (extension boot-service-type)) default))
(define shepherd-services
  ((service-extension-compute (extension shepherd-root-service-type)) default))

(test-equal "default configuration saves the clock under /var/lib every 5 minutes"
  '("/var/lib/last-good-clock" "*/5 * * * *")
  (list (last-good-clock-configuration-file default)
        (last-good-clock-configuration-schedule default)))

(test-assert "service type has a default configuration"
  (last-good-clock-configuration? default))

(test-assert "boot extension restores the saved clock before Shepherd starts"
  (string-contains (object->string (gexp->approximate-sexp boot-gexp))
                   "restore"))

(test-equal "Shepherd extension provides one user-processes timer"
  '(1 (last-good-clock) (user-processes))
  (let ((service (car shepherd-services)))
    (list (length shepherd-services)
          (shepherd-service-provision service)
          (shepherd-service-requirement service))))

(test-assert "timer updates every 5 minutes"
  (string-contains
   (object->string
    (gexp->approximate-sexp
     (shepherd-service-start (car shepherd-services))))
   "*/5 * * * *"))

(for-each
 (lambda (config)
   (test-error "invalid configuration is rejected" #t
     (last-good-clock-program config)))
 (list (last-good-clock-configuration (file "relative"))
       (last-good-clock-configuration (file "/"))
       (last-good-clock-configuration (file "/gnu/store/test"))
       (last-good-clock-configuration (file "/var/lib/../clock"))
       (last-good-clock-configuration (schedule ""))
       (last-good-clock-configuration (schedule "bad\nschedule"))))

(with-store store
  (let ((directory (mkdtemp (string-append (or (getenv "TMPDIR") "/tmp")
                                          "/last-good-clock-test-XXXXXX"))))
    (dynamic-wind
      (const #t)
      (lambda ()
        (let* ((file (string-append directory "/clock"))
               (config (last-good-clock-configuration (file file)))
               (drv (run-with-store
                        store
                      (lower-object (last-good-clock-program config)
                                    "x86_64-linux" #:target #f)))
               (program (derivation->output-path drv)))
          (build-derivations store (list drv))
          (test-assert "update creates a missing clock file"
            (let ((before (current-time)))
              (and (zero? (system* program "update"))
                   (file-exists? file)
                   (let ((saved (stat:mtime (stat file))))
                     (and (>= saved before)
                          (<= saved (current-time)))))))
          (test-assert "update refuses to move the saved clock backwards"
            (begin
              (utime file 2000000000 2000000000)
              (and (zero? (system* program "update"))
                   (= 2000000000 (stat:mtime (stat file))))))
          (test-assert "update advances an older saved clock"
            (begin
              (utime file 1000000000 1000000000)
              (let ((before (current-time)))
                (and (zero? (system* program "update"))
                     (let ((saved (stat:mtime (stat file))))
                       (and (> saved 1000000000)
                            (>= saved before)
                            (<= saved (current-time))))))))
          (test-assert "restore leaves the clock unchanged when it is already ahead"
            (begin
              (utime file 1000000000 1000000000)
              (let ((before (current-time)))
                (and (zero? (system* program "restore"))
                     (>= (current-time) before)))))
          (test-assert "unknown actions are rejected"
            (not (zero? (with-error-to-file "/dev/null"
                          (lambda () (system* program "invalid"))))))))
      (lambda () (delete-file-recursively directory)))))

(test-end "last-good-clock")
(exit (zero? (test-runner-fail-count runner)))
