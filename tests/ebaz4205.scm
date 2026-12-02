(use-modules (gnu) (gnu image) (gnu services) (gnu system image)
             (gnu system images ebaz4205)
             (guix derivations) (guix gexp) (guix grafts) (guix monads)
             (guix packages) (guix platform) (guix store)
             (rnrs bytevectors) (rnrs io ports)
             (spartan bootloader ebaz4205) (spartan packages ebaz4205)
             (spartan packages raspberrypi) (spartan system build-policy)
             (srfi srfi-1) (srfi srfi-64))

(test-begin "ebaz4205")
(define images (list ebaz4205-barebones-raw-image ebaz4205-with-crystal-barebones-raw-image))
(define systems (list ebaz4205-barebones-os ebaz4205-with-crystal-barebones-os))
(define converted (map operating-system-for-image images))
(define loaders (list u-boot-ebaz4205-bootloader u-boot-ebaz4205-with-crystal-bootloader))

(test-equal "EBAZ4205 images select ARMv7"
  '("armhf-linux" "armhf-linux") (map (compose platform-system image-platform) images))
(test-assert "generic kernel and board policy survive service folding and image conversion"
  (every (lambda (os)
           (and (eq? %ebaz4205-build-policy (operating-system-build-policy os))
                (service? (fold-services (operating-system-services os)))
                (eq? (operating-system-kernel os)
                     (build-policy-package %ebaz4205-build-policy linux-arm-generic))))
         (append systems converted)))
(test-assert "persistent MBR layout has a bootable FAT and growable ext4 second"
  (every (lambda (img)
           (and (eq? 'mbr (image-partition-table-type img))
                (not (image-volatile-root? img))
                (member 'boot (partition-flags (car (image-partitions img))))
                (equal? '(("EBAZBOOT" "fat32") ("Guix" "ext4"))
                        (map (lambda (p) (list (partition-label p) (partition-file-system p)))
                             (image-partitions img))))) images))
(test-assert "variant constructors override the other OS bootloader"
  (every (lambda (img loader)
           (eq? loader (bootloader-configuration-bootloader
                        (operating-system-bootloader (operating-system-for-image img)))))
         (list (os->image ebaz4205-with-crystal-barebones-os #:type ebaz4205-image-type)
               (os->image ebaz4205-barebones-os #:type ebaz4205-with-crystal-image-type))
         loaders))

(define fixture (file-union "ebaz4205-test-kernel" '()))
(define (entry suffix)
  (menu-entry
    (label suffix)
    (linux (file-append fixture (string-append "/" suffix "/zImage")))
    (initrd (file-append fixture (string-append "/" suffix "/initrd")))
    (linux-arguments (list "console=ttyPS0,115200" #~(string-append "--system=" #$suffix)
                           "note=it's-a-test"))))

(with-store store
  (parameterize ((%graft? #f))
    (let ((drv (run-with-store store
                 (lower-object (primitive-load "ci/ebaz4205-assets-check.scm")))))
      (test-assert "offline FPGA, handoff and source-integrity checks"
        (build-derivations store (list drv))))
    (for-each
     (lambda (loader variant)
       (let* ((config (bootloader-configuration (bootloader loader) (targets '("/boot/firmware"))))
              (file ((bootloader-configuration-file-generator loader)
                     config (list (entry "current")) #:old-entries (list (entry "previous"))))
              (drv (run-with-store store (lower-object file))))
         (let* ((bootstrap (run-with-store store (lower-object (bootloader-package loader))))
                (output (derivation->output-path bootstrap)))
           (build-derivations store (list bootstrap))
           (let ((header (call-with-input-file (string-append output "/BOOT.BIN")
                           (lambda (port) (get-bytevector-n port 64)) #:binary #t)))
             (test-equal "FAT bootstrap contains a Zynq BootROM SPL image" #x584c4e58
               (bytevector-u32-ref header #x24 (endianness little))))
           (test-assert "FAT bootstrap includes the U-Boot second-stage image"
             (file-exists? (string-append output "/u-boot.img"))))
         (build-derivations store (list drv))
         (let* ((bytes (call-with-input-file (derivation->output-path drv) get-bytevector-all #:binary #t))
                (text-bytes (make-bytevector (- (bytevector-length bytes) 72))))
           (test-equal "boot.scr has U-Boot script magic" #x27051956
             (bytevector-u32-ref bytes 0 (endianness big)))
           (bytevector-copy! bytes 72 text-bytes 0 (bytevector-length text-bytes))
           (let ((text (utf8->string text-bytes)))
             (test-assert "selected generation retains kernel, initrd, FPGA and arguments"
               (every (lambda (fragment) (string-contains text fragment))
                      (list (string-append "ebaz4205-bitstream-" variant)
                            "/lib/dtbs/xilinx/zynq-ebaz4205.dtb"
                            "/current/zImage" "/previous/zImage"
                            "/current/initrd" "/previous/initrd"
                            "--system=current" "--system=previous" "note=it'\\''s-a-test"
                            "fpga loadb 0 0x04000000 ${filesize} && size"
                            "bootz 0x02080000 0x06000000:${guix_initrd_size} 0x01000000")))
             (test-assert "bounded loads, volatile selection and fail-closed boot"
               (and (string-contains text "test 0x${filesize} -le 0x08000000 && load")
                    (string-contains text "setenv fdt_high 0x0dffffff")
                    (string-contains text "if test -z \"${guix_entry}\"")
                    (string-contains text "if test \"${guix_entry}\" = 1; then")
                    (string-contains text "exit 1\nfi\n")
                    (not (string-contains text "saveenv"))))
             (test-equal "only the crystal variant disables mainline's alternative PHY clock"
               (string=? variant "with-crystal")
               (and (string-contains text "fclk-enable '<0>'")
                    (string-contains text "assigned-clocks && fdt rm") #t))))))
     loaders '("no-crystal" "with-crystal"))))

(define runner (test-runner-current))
(test-end "ebaz4205")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
