(use-modules (system foreign) (fibers) (fibers timers))

(unless (= (sizeof long) 4)
  (error "This regression must run with a 32-bit Guile"))

(define set-elapsed
  (pointer->procedure void
                      (dynamic-func "set_test_clock_elapsed"
                                    (dynamic-link (getenv "LD_PRELOAD")))
                      (list int64)))

(define (check-time seconds)
  (set-elapsed seconds)
  (let ((actual (get-internal-real-time))
        (expected (* seconds internal-time-units-per-second)))
    (unless (< (abs (- actual expected)) (* 10 internal-time-units-per-second))
      (error "Elapsed time overflowed before reaching Scheme" seconds actual expected))))

;; Positive overrun, a backward step, and an epoch-to-modern-date NTP step.
(for-each check-time (list (* 25 86400) (* -25 86400) (* 50 365 86400)))

(set-elapsed 0)
(run-fibers
 (lambda ()
   (spawn-fiber (lambda () (sleep 0.01) (set-elapsed (* 50 365 86400))))
   (sleep 0.05))
 #:parallelism 1)
(display "PASS: 32-bit elapsed-time arithmetic and Fibers 1.1 after clock steps\n")
