;; Build and link the actual device/host example. Run --describe on the host
;; without touching accelerator devices; physical execution is a board check.
(use-modules (gnu packages base) (gnu packages bash) (gnu packages commencement)
             (gnu packages pkg-config)
             (guix packages) (guix gexp) (guix build-system trivial)
             (spartan packages epiphany))

(package
  (inherit epiphany-sdk)
  (name "epiphany-sdk-check")
  (build-system trivial-build-system)
  (arguments
   (list #:modules '((guix build utils))
         #:builder
         #~(begin
             (use-modules (guix build utils) (rnrs bytevectors) (rnrs io ports))
             (set-path-environment-variable
              "PATH" '("bin")
              (list #$epiphany-toolchain #$gcc-toolchain #$pkg-config #$gnu-make))
             (set-path-environment-variable "C_INCLUDE_PATH" '("include") (list #$gcc-toolchain))
             (set-path-environment-variable "LIBRARY_PATH" '("lib" "lib64") (list #$gcc-toolchain))
             (setenv "PKG_CONFIG_PATH" #$(file-append epiphany-host-libs "/lib/pkgconfig"))
             (setenv "EPIPHANY_HDF" #$(file-append epiphany-bsp "/share/epiphany/bsps/current/platform.hdf"))
             (copy-recursively #$(file-append epiphany-examples "/share/epiphany/examples/guix") ".")
             (for-each (lambda (file) (chmod file #o644)) '("host.c" "device.c" "Makefile"))
             (invoke "make" (string-append "SHELL=" #$(file-append bash-minimal "/bin/sh")))
             (invoke "epiphany-elf-readelf" "-h" "device.elf")
             (let ((header (call-with-input-file "device.elf"
                             (lambda (port) (get-bytevector-n port 64)) #:binary #t)))
               (unless (and (= 1 (bytevector-u8-ref header 4))
                            (= 1 (bytevector-u8-ref header 5))
                            (= #x1223 (bytevector-u16-ref header 18 (endianness little))))
                 (error "Device executable is not an Epiphany ELF")))
             (invoke "./host" "--describe")
             ;; Also exercise the compiled-in BSP default without SDK variables.
             (unsetenv "EPIPHANY_HDF")
             (unsetenv "EPIPHANY_HOME")
             (invoke "./host" "--describe")
             (mkdir-p #$output)
             (install-file "host" #$output)
             (install-file "device.elf" #$output))))
  (propagated-inputs '()))
