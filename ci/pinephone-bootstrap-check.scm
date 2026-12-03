(use-modules (guix gexp) (guix modules)
             (spartan bootloader pinephone) (spartan packages pinephone))

(with-imported-modules (source-module-closure '((gnu build bootloader)))
  (computed-file
   "pinephone-bootstrap-check"
   #~(begin
       (use-modules (gnu build bootloader) (ice-9 textual-ports)
                    (rnrs bytevectors) (rnrs io ports))
       (define source
         #$(file-append u-boot-pinephone "/libexec/u-boot-sunxi-with-spl.bin"))
       (define config
         (call-with-input-file #$(file-append u-boot-pinephone "/libexec/.config")
           get-string-all))
       (define bytes (call-with-input-file source get-bytevector-all #:binary #t))
       (unless (and (string-contains config "CONFIG_DRAM_CLK=528\n")
                    (string-contains config "CONFIG_PINEPHONE_DT_SELECTION=y\n")
                    (string-contains config "CONFIG_DEFAULT_DEVICE_TREE=\"sun50i-a64-pinephone-1.2\""))
         (error "PinePhone U-Boot board/DRAM configuration changed"))
       (unless (and (bytevector=? (string->utf8 "eGON.BT0")
                                 (let ((magic (make-bytevector 8)))
                                   (bytevector-copy! bytes 4 magic 0 8) magic))
                    (= #xd00dfeed (bytevector-u32-ref bytes #x8000 (endianness big))))
         (error "PinePhone combined SPL/FIT image layout changed"))
       (mkdir #$output)
       (define target (string-append #$output "/boot-area.img"))
       (call-with-output-file target
         (lambda (port) (truncate-file port (* 4 1024 1024))))
       (#$install-pinephone-u-boot #$u-boot-pinephone 1 target)
       (call-with-input-file target
         (lambda (port)
           (seek port 8192 SEEK_SET)
           (unless (bytevector=? bytes (get-bytevector-n port (bytevector-length bytes)))
             (error "Raw PinePhone bootstrap installation changed the payload")))
         #:binary #t))))
