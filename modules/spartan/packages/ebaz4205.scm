(define-module (spartan packages ebaz4205)
  #:use-module (gnu packages bootloaders)
  #:use-module (guix build-system copy)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:export (ebaz4205-file
            ebaz4205-bitstream-no-crystal ebaz4205-bitstream-with-crystal
            u-boot-ebaz4205 u-boot-ebaz4205-with-crystal))

(define (ebaz4205-file name)
  (local-file
   (canonicalize-path
    (or (search-path %load-path (string-append "spartan/files/ebaz4205/" name))
        (error "Missing EBAZ4205 channel asset" name)))
   (basename name)))

(define (make-ebaz4205-bitstream variant version home-page license)
  (package
    (name (string-append "ebaz4205-bitstream-" variant))
    (version version)
    (source #f)
    (build-system copy-build-system)
    (arguments
     (list #:install-plan
           #~'((#$(ebaz4205-file (string-append variant "/fpga.bit"))
                "lib/firmware/ebaz4205.bit")
               (#$(ebaz4205-file (string-append variant "/LICENSE"))
                "share/doc/ebaz4205/LICENSE")
               (#$(ebaz4205-file (string-append variant "/manifest.json"))
                "share/doc/ebaz4205/manifest.json")
               #$@(if (string=? variant "with-crystal")
                      (list #~(#$(ebaz4205-file "COPYING.GPL-3.0")
                                "share/doc/ebaz4205/COPYING.GPL-3.0"))
                      '())
               (#$(ebaz4205-file "README.org") "share/doc/ebaz4205/README.org"))
           #:phases #~(modify-phases %standard-phases (delete 'unpack))))
    (home-page home-page)
    (synopsis (string-append "EBAZ4205 XC7Z010 Ethernet FPGA bitstream (" variant ")"))
    (description
     "FPGA configuration routing the Zynq processing system's Ethernet MII and
MDIO signals to the EBAZ4205 PHY.  The no-crystal variant also routes FCLK3 to
the PHY reference-clock input.  Use the matching board initialization and
device-tree clock configuration.")
    (license license)))

(define ebaz4205-bitstream-no-crystal
  (make-ebaz4205-bitstream "no-crystal" "2021.11.18"
                          "https://github.com/KeitetsuWorks/EBAZ4205" license:expat))

(define ebaz4205-bitstream-with-crystal
  (make-ebaz4205-bitstream "with-crystal" "2019.12.09"
                          "https://github.com/nightseas/ebit_z7010" license:gpl3+))

(define (make-ebaz4205-u-boot variant)
  (let ((base
         (make-u-boot-package
          "ebaz4205" "arm-linux-gnueabihf"
          #:name-suffix (if (string=? variant "no-crystal") "" "-with-crystal")
          #:defconfig (ebaz4205-file "u-boot.defconfig"))))
    (package
      (inherit base)
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:phases phases)
          #~(modify-phases #$phases
              (add-before 'configure 'install-ebaz4205-initialization
                (lambda _
                  ;; A separate PS table per design: their IO PLLs differ.
                  (copy-file #$(ebaz4205-file (string-append variant "/ps7_init_gpl.c"))
                             "board/xilinx/zynq/ps7_init_gpl.c")
                  (copy-file #$(ebaz4205-file (string-append variant "/ps7_init_gpl.h"))
                             "board/xilinx/zynq/ps7_init_gpl.h")
                  ;; Modern U-Boot treats old-style function declarations as
                  ;; errors. Adapt prototypes only, preserving every PS table.
                  (substitute* '("board/xilinx/zynq/ps7_init_gpl.c"
                                 "board/xilinx/zynq/ps7_init_gpl.h")
                    (("^([a-zA-Z_][a-zA-Z0-9_ *]*)\\([[:blank:]]*\\)" _ prefix)
                     (string-append prefix "(void)")))
                  ;; The upstream board DT lacks the SPL retention markers.
                  (call-with-output-file
                      "arch/arm/dts/zynq-ebaz4205-u-boot.dtsi"
                    (lambda (port)
                      (display "/ { aliases { mmc0 = &sdhci0; }; memory@0 { bootph-all; }; };\n&uart1 { bootph-all; };\n&sdhci0 { bootph-all; non-removable; };\n" port)))
                  #$@(if (string=? variant "with-crystal")
                         (list
                          #~(substitute* "dts/upstream/src/arm/xilinx/zynq-ebaz4205.dts"
                              (("fclk-enable = <8>;") "fclk-enable = <0>;")
                              (("assigned-clocks = <&clkc 18>;") "")
                              (("assigned-clock-rates = <25000000>;") "")))
                         '())))
              (add-after 'install 'install-sd-boot-payload
                (lambda _
                  ;; Zynq BootROM reads the mkimage-wrapped SPL from FAT.
                  (install-file "spl/boot.bin" (string-append #$output "/libexec/ebaz4205"))
                  (rename-file (string-append #$output "/libexec/ebaz4205/boot.bin")
                               (string-append #$output "/libexec/ebaz4205/BOOT.BIN"))
                  (install-file "u-boot.img" (string-append #$output "/libexec/ebaz4205"))))))))
      (synopsis (string-append "SD-boot U-Boot and SPL for EBAZ4205 (" variant ")"))
      (description
       "U-Boot and a Zynq BootROM-compatible SPL image with the EBAZ4205 DDR,
MIO and clock initialization matching the selected FPGA design.  Boots a
generation-aware Guix script from SD partition two; the environment is volatile.")
      (license license:gpl2+))))

(define u-boot-ebaz4205 (make-ebaz4205-u-boot "no-crystal"))
(define u-boot-ebaz4205-with-crystal (make-ebaz4205-u-boot "with-crystal"))
