(use-modules (gnu)
             (gnu image)
             (gnu services)
             (gnu system image)
             (gnu system images parallella)
             (gcrypt hash)
             (guix base16)
             (guix derivations)
             (guix gexp)
             (guix grafts)
             (guix monads)
             (guix packages)
             (guix platform)
             (guix store)
             (ice-9 textual-ports)
             (rnrs bytevectors)
             (rnrs io ports)
             (spartan bootloader parallella)
             (spartan packages parallella)
             (spartan system build-policy)
             (srfi srfi-1)
             (srfi srfi-64))

(test-begin "parallella")

(define images (list parallella-barebones-raw-image parallella-headless-barebones-raw-image))
(define systems (list parallella-barebones-os parallella-headless-barebones-os))
(define converted (map operating-system-for-image images))
(define loaders (list u-boot-parallella-bootloader u-boot-parallella-headless-bootloader))

(test-equal "Parallella images select ARMv7"
  '("armhf-linux" "armhf-linux")
  (map (compose platform-system image-platform) images))

(test-assert "service graphs and ARMv7 build policies survive image conversion"
  (every (lambda (os)
           (and (eq? %parallella-build-policy (operating-system-build-policy os))
                (service? (fold-services (operating-system-services os)))
                (eq? (operating-system-kernel os)
                     (build-policy-package %parallella-build-policy linux-parallella))))
         (append systems converted)))

(test-assert "Epiphany development software remains opt-in in both barebones profiles"
  (every
   (lambda (os)
     (let ((packages (service-value
                      (fold-services (operating-system-services os)
                                     #:target-type profile-service-type))))
       (not (any (lambda (p)
                   (and (package? p) (string-prefix? "epiphany-" (package-name p))))
                 packages))))
   (append systems converted)))

(test-assert "persistent MBR layout has a FAT bootstrap and growable ext4 second"
  (every
   (lambda (img)
     (and (eq? 'mbr (image-partition-table-type img))
          (not (image-volatile-root? img))
          (equal? '(("PARABOOT" "fat32") ("Guix" "ext4"))
                  (map (lambda (p) (list (partition-label p) (partition-file-system p)))
                       (image-partitions img))))) images))

(test-assert "each image retains its paired variant's bootloader"
  (every (lambda (os loader)
           (eq? loader (bootloader-configuration-bootloader (operating-system-bootloader os))))
         converted loaders))

(test-assert "named constructors select their variant even when inheriting the other OS"
  (every (lambda (img loader)
           (eq? loader
                (bootloader-configuration-bootloader
                 (operating-system-bootloader (operating-system-for-image img)))))
         (list (os->image parallella-headless-barebones-os #:type parallella-image-type)
               (os->image parallella-barebones-os #:type parallella-headless-image-type))
         loaders))

(test-assert "boot configuration lives on root and QSPI firmware is not a disk-image payload"
  (every (lambda (loader)
           (and (string=? "/boot/parallella/boot.scr" (bootloader-configuration-file loader))
                (not (bootloader-disk-image-installer loader)))) loaders))

(test-assert "the immutable FAT bridge loads the root script after importing uEnv"
  (let ((text (plain-file-content (@@ (spartan bootloader parallella) parallella-uenv))))
    (and (string-contains text "sdboot=load mmc 0:2 0x01000000 /boot/parallella/boot.scr && source")
         (not (string-contains text "saveenv")))))

(for-each
 (lambda (name expected)
   (test-equal (string-append "published FPGA bytes are unchanged: " name)
     expected
     (call-with-input-file (local-file-file (parallella-file name))
       (lambda (port) (bytevector->base16-string (sha256 (get-bytevector-all port))))
       #:binary #t)))
 '("parallella_e16_hdmi_gpiose_7010.bit.bin" "parallella_e16_headless_gpiose_7010.bit.bin")
 '("f5c5a90e1c3998ace4e1e9824f012df905c89d4f47c87c596082b6b0d15cde44"
   "2bff7c43721c9f5890536cc8fc7f8016ce1b56fe64af00a5a5789311b86cbe5b"))

;; Exercise the real generator and mkimage, without realizing the ARM kernel.
;; Each entry has a different kernel/initrd so rollback artifact pairing is tested.
(define fixture (file-union "parallella-test-kernel" '()))
(define (entry suffix)
  (menu-entry
    (label (string-append "Guix " suffix))
    (linux (file-append fixture (string-append "/" suffix "/zImage")))
    (initrd (file-append fixture (string-append "/" suffix "/initrd")))
    (linux-arguments (list "console=ttyPS0,115200"
                           #~(string-append "--system=" #$suffix)
                           "note=it's-a-test"))))

(with-store store
  (parameterize ((%graft? #f))
    (for-each
     (lambda (loader variant)
       (let* ((config (bootloader-configuration (bootloader loader) (targets '("/boot/firmware"))))
              (file ((bootloader-configuration-file-generator loader)
                     config (list (entry "current")) #:old-entries (list (entry "previous"))))
              (drv (run-with-store store (lower-object file))))
         (build-derivations store (list drv))
         (let* ((bytes (call-with-input-file (derivation->output-path drv) get-bytevector-all #:binary #t))
                (text-bytes (make-bytevector (- (bytevector-length bytes) 72))))
           (test-equal "boot.scr has the U-Boot legacy image magic" #x27051956
             (bytevector-u32-ref bytes 0 (endianness big)))
           (test-equal "boot.scr declares an ARM script" '(2 6)
             (list (bytevector-u8-ref bytes 29) (bytevector-u8-ref bytes 30)))
           (bytevector-copy! bytes 72 text-bytes 0 (bytevector-length text-bytes))
           (let ((text (utf8->string text-bytes)))
             (test-assert (string-append (symbol->string variant) " script pairs DTB, FPGA and initrd with rollback entries")
               (every (lambda (fragment) (string-contains text fragment))
                      (list (string-append "/lib/dtbs/xilinx/zynq-parallella-" (symbol->string variant) ".dtb")
                            (string-append "parallella-bitstream-" (symbol->string variant) "-7010")
                            "/current/zImage" "/previous/zImage" "/current/initrd" "/previous/initrd"
                            "--system=current" "--system=previous" "note=it'\\''s-a-test"
                            "fpga load 0 0x04000000 ${filesize} && load"
                            "0x10000000:${guix_initrd_size}" "setenv guix_entry 0")))
             (test-assert "load/probe sequence stops on failure and preserves a selected rollback entry"
               (and (string-contains text "if test -z \"${guix_entry}\"")
                    (string-contains text "if test \"${guix_entry}\" = 1; then")
                    (string-contains text "exit 1\nfi\n")
                    (not (string-contains text "saveenv"))))))))
     loaders '(hdmi headless))))

(define runner (test-runner-current))
(test-end "parallella")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
