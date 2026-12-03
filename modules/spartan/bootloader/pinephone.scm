(define-module (spartan bootloader pinephone)
  #:use-module (gnu bootloader)
  #:use-module (gnu bootloader u-boot)
  #:use-module (guix gexp)
  #:use-module (spartan packages pinephone)
  #:export (u-boot-pinephone-bootloader install-pinephone-u-boot))

(define install-pinephone-u-boot
  ;; The A64 BootROM reads SPL at 8 KiB.  Current U-Boot's combined image
  ;; already contains its FIT (BL31 + Crust + U-Boot); write it exactly once.
  ;; The first partition starts at 4 MiB, beyond the reserved boot area.
  #~(lambda (bootloader root-index image)
      (let* ((file (string-append bootloader "/libexec/u-boot-sunxi-with-spl.bin"))
             (size (stat:size (stat file))))
        (unless (<= (+ 8192 size) (* 4 1024 1024))
          (error "PinePhone U-Boot exceeds its reserved boot area" file size))
        (write-file-on-device file size image 8192))))

(define u-boot-pinephone-bootloader
  (bootloader
    (inherit u-boot-bootloader)
    (name 'u-boot-pinephone)
    (package u-boot-pinephone)
    ;; Reconfiguration updates Extlinux generations, not raw boot sectors.
    (installer #f)
    (disk-image-installer install-pinephone-u-boot)))
