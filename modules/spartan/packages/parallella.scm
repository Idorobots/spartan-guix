(define-module (spartan packages parallella)
  #:use-module (gnu packages linux)
  #:use-module (guix build-system copy)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:export (parallella-file
            parallella-bitstream-hdmi-7010
            parallella-bitstream-headless-7010
            linux-parallella))

(define (parallella-file name)
  (local-file
   (canonicalize-path
    (or (search-path %load-path (string-append "spartan/files/parallella/" name))
        (error "Missing Parallella channel asset" name)))
   name))

(define (make-bitstream variant)
  (let ((file (string-append "parallella_e16_" variant "_gpiose_7010.bit.bin")))
    (package
      (name (string-append "parallella-bitstream-" variant "-7010"))
      (version "2019.09.25")
      (source #f)
      (build-system copy-build-system)
      (arguments
       (list #:install-plan
             #~'((#$(parallella-file file) "lib/firmware/parallella.bit.bin")
                 (#$(parallella-file "COPYING.MIT") "share/doc/parallella/COPYING.MIT")
                 (#$(parallella-file "README.org") "share/doc/parallella/README.org"))
             #:phases #~(modify-phases %standard-phases (delete 'unpack))))
      (home-page "https://github.com/parallella/parabuntu")
      (synopsis (string-append "Parallella E16 XC7Z010 " variant " FPGA bitstream"))
      (description
       "Published FPGA configuration for the Parallella with an XC7Z010 and
Epiphany-III. USB and eLink are retained in both variants. Select the matching
board device tree when loading this bitstream.")
      (license license:expat))))

(define parallella-bitstream-hdmi-7010 (make-bitstream "hdmi"))
(define parallella-bitstream-headless-7010 (make-bitstream "headless"))

(define linux-parallella-source
  ;; ADI carries the AXI HDMI driver absent from mainline Linux. Pin its
  ;; 2026_R1 tree; do not silently substitute the basic mainline Parallella DT.
  (origin
    (method url-fetch)
    (uri "https://codeload.github.com/analogdevicesinc/linux/tar.gz/40201abd70d8f7848547a09fc7e366fba064483c")
    (file-name "linux-parallella-6.12.0.tar.gz")
    (sha256 (base32 "1gndxfgnvm88whg4gy6apxn8b1plg0c6srib26fwgn7zyigp3395"))))

(define %parallella-kernel-options
  '(("CONFIG_ARCH_ZYNQ" . #t)
    ("CONFIG_SMP" . #t)
    ("CONFIG_SERIAL_XILINX_PS_UART" . #t)
    ("CONFIG_SERIAL_XILINX_PS_UART_CONSOLE" . #t)
    ("CONFIG_MMC" . #t)
    ("CONFIG_MMC_BLOCK" . #t)
    ("CONFIG_MMC_SDHCI" . #t)
    ("CONFIG_MMC_SDHCI_PLTFM" . #t)
    ("CONFIG_MMC_SDHCI_OF_ARASAN" . #t)
    ("CONFIG_EXT4_FS" . #t)
    ("CONFIG_VFAT_FS" . #t)
    ("CONFIG_MACB" . #t)
    ("CONFIG_MARVELL_PHY" . #t)
    ("CONFIG_I2C_CADENCE" . #t)
    ("CONFIG_REGULATOR_ISL9305" . #t)
    ("CONFIG_USB_CHIPIDEA" . #t)
    ("CONFIG_USB_CHIPIDEA_HOST" . #t)
    ("CONFIG_USB_CHIPIDEA_UDC" . #t)
    ("CONFIG_USB_PHY" . #t)
    ("CONFIG_NOP_USB_XCEIV" . #t)
    ("CONFIG_USB_ULPI" . #t)
    ("CONFIG_USB_ULPI_VIEWPORT" . #t)
    ("CONFIG_DRM" . #t)
    ("CONFIG_DRM_ADI_AXI_HDMI" . #t)
    ("CONFIG_DRM_I2C_ADV7511" . #t)
    ("CONFIG_DMADEVICES" . #t)
    ("CONFIG_AXI_DMAC" . #t)
    ("CONFIG_COMMON_CLK_AXI_CLKGEN" . #t)
    ("CONFIG_CMA" . #t)
    ("CONFIG_DMA_CMA" . #t)
    ("CONFIG_DRM_FBDEV_EMULATION" . #t)
    ("CONFIG_FRAMEBUFFER_CONSOLE" . #t)
    ("CONFIG_EPIPHANY" . #t)))

(define %parallella-linux-options
  (append %parallella-kernel-options
          ((@@ (gnu packages linux) default-extra-linux-options) "6.12.0")))

(define linux-parallella
  (let ((base
         ((@@ (gnu packages linux) make-linux*)
          "6.12.0" linux-parallella-source '("armhf-linux") '()
          #:extra-version "parallella"
          ;; Same ARMv7 foundation as linux-arm-generic.
          #:defconfig "multi_v7_defconfig"
          #:extra-options
          %parallella-linux-options)))
    (package
      (inherit base)
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:phases phases)
          #~(modify-phases #$phases
              (add-after 'unpack 'install-parallella-board-support
                (lambda _
                  (copy-file #$(parallella-file "zynq-parallella1.dtsi")
                             "arch/arm/boot/dts/xilinx/zynq-parallella1.dtsi")
                  (copy-file #$(parallella-file "zynq-parallella-hdmi.dts")
                             "arch/arm/boot/dts/xilinx/zynq-parallella-hdmi.dts")
                  (copy-file #$(parallella-file "zynq-parallella-headless.dts")
                             "arch/arm/boot/dts/xilinx/zynq-parallella-headless.dts")
                  (call-with-port (open-file "arch/arm/boot/dts/xilinx/Makefile" "a")
                    (lambda (port)
                      (display "\ndtb-$(CONFIG_ARCH_ZYNQ) += zynq-parallella-hdmi.dtb zynq-parallella-headless.dtb\n" port)))
                  (copy-file #$(parallella-file "epiphany.c") "drivers/misc/epiphany.c")
                  (copy-file #$(parallella-file "epiphany.h") "drivers/misc/epiphany.h")
                  (mkdir-p "include/uapi/misc")
                  (copy-file #$(parallella-file "epiphany-uapi.h") "include/uapi/misc/epiphany.h")
                  (call-with-port (open-file "drivers/misc/Makefile" "a")
                    (lambda (port) (display "\nobj-$(CONFIG_EPIPHANY) += epiphany.o\n" port)))
                  (call-with-port (open-file "drivers/misc/Kconfig" "a")
                    (lambda (port)
                      (display "\nconfig EPIPHANY\n\tbool \"Adapteva Epiphany eLink\"\n\tdepends on ARCH_ZYNQ && OF && REGULATOR\n" port)))))
              (replace 'configure
                (lambda _
                  (invoke "make" "multi_v7_defconfig")
                  (call-with-port (open-file ".config" "a")
                    (lambda (port)
                      (display #$((@@ (gnu packages linux) config->string)
                                  %parallella-linux-options) port)))
                  (invoke "make" "olddefconfig")))
              (add-after 'configure 'check-parallella-configuration
                (lambda _
                  (use-modules (ice-9 textual-ports))
                  ;; Fail here, rather than shipping a silently ignored option.
                  (let ((config (call-with-input-file ".config" get-string-all)))
                    (for-each
                     (lambda (option)
                       (unless (string-contains config (string-append (car option) "=y\n"))
                         (error "Required Parallella kernel option is disabled" (car option))))
                     '#$%parallella-kernel-options))))))))
      (home-page "https://github.com/analogdevicesinc/linux")
      (synopsis "ARMv7 Linux kernel for Parallella HDMI, USB and Epiphany")
      (description
       "Analog Devices Linux with the Parallella XC7Z010 HDMI and headless
device trees and the Epiphany eLink driver adapted to Linux 6.12. Both device
trees reserve the accelerator's shared RAM and require their matching FPGA
bitstream to be loaded before Linux starts.")
      (license license:gpl2))))
