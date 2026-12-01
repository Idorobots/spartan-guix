;; Compile the actual board driver objects and DTBs without building unrelated
;; multi_v7 modules. Run with guix build -L modules --target=arm-linux-gnueabihf
;; --no-grafts -f ci/parallella-kernel-check.scm.
(use-modules (guix packages) (guix gexp) (guix utils)
             (spartan packages parallella))

(package
  (inherit linux-parallella)
  (name "parallella-kernel-check")
  (arguments
   (substitute-keyword-arguments (package-arguments linux-parallella)
     ((#:phases phases)
      #~(modify-phases #$phases
          (replace 'build
            (lambda* (#:key make-flags #:allow-other-keys)
              (apply invoke "make" "-j4"
                     "xilinx/zynq-parallella-hdmi.dtb"
                     "xilinx/zynq-parallella-headless.dtb" make-flags)
              (apply invoke "make" "-j4"
                     "drivers/misc/epiphany.o"
                     "drivers/gpu/drm/adi_axi_hdmi/"
                     "drivers/gpu/drm/bridge/adv7511/"
                     "drivers/dma/dma-axi-dmac.o"
                     "drivers/clk/clk-axi-clkgen.o" make-flags)))
          (replace 'install
            (lambda _
              (mkdir-p #$output)
              (install-file ".config" #$output)
              (for-each
               (lambda (file) (install-file file #$output))
               '("arch/arm/boot/dts/xilinx/zynq-parallella-hdmi.dtb"
                 "arch/arm/boot/dts/xilinx/zynq-parallella-headless.dtb"
                 "drivers/misc/epiphany.o")))))))))
