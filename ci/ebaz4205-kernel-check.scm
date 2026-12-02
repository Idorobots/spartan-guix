;; Exercise the unchanged generic kernel's actual board DT and PS drivers.
(use-modules (gnu packages bootloaders) (guix packages) (guix gexp) (guix utils)
             (spartan packages raspberrypi))

(package
  (inherit linux-arm-generic)
  (name "ebaz4205-kernel-check")
  (native-inputs (modify-inputs (package-native-inputs linux-arm-generic) (prepend dtc)))
  (arguments
   (substitute-keyword-arguments (package-arguments linux-arm-generic)
     ((#:phases phases)
      #~(modify-phases #$phases
          (add-after 'configure 'check-ebaz4205-options
            (lambda _
              (use-modules (ice-9 textual-ports))
              (let ((config (call-with-input-file ".config" get-string-all)))
                (for-each
                 (lambda (option)
                   (unless (string-contains config (string-append option "=y\n"))
                     (error "Generic kernel lacks required EBAZ4205 support" option)))
                 '("CONFIG_ARCH_ZYNQ" "CONFIG_SERIAL_XILINX_PS_UART"
                   "CONFIG_SERIAL_XILINX_PS_UART_CONSOLE" "CONFIG_MACB"
                   "CONFIG_ICPLUS_PHY" "CONFIG_MMC_BLOCK" "CONFIG_MMC_SDHCI"
                   "CONFIG_MMC_SDHCI_OF_ARASAN" "CONFIG_EXT4_FS" "CONFIG_VFAT_FS")))))
          (replace 'build
            (lambda* (#:key make-flags #:allow-other-keys)
              (apply invoke "make" "-j4" "xilinx/zynq-ebaz4205.dtb" make-flags)
              (apply invoke "make" "-j4"
                     "drivers/net/ethernet/cadence/" "drivers/net/phy/icplus.o"
                     "drivers/mmc/host/sdhci-of-arasan.o"
                     "drivers/tty/serial/xilinx_uartps.o" "drivers/clk/zynq/"
                     make-flags)))
          (replace 'install
            (lambda _
              (use-modules (ice-9 popen) (ice-9 textual-ports))
              (define dtb "arch/arm/boot/dts/xilinx/zynq-ebaz4205.dtb")
              (define bus
                (if (zero? (system* #+(file-append dtc "/bin/fdtget") "-p" dtb "/axi"))
                    "/axi" "/amba"))
              (define clock-node (string-append bus "/slcr@f8000000/clkc@100"))
              (define ethernet-node (string-append bus "/ethernet@e000b000"))
              (define (property node name)
                (let* ((port (open-pipe* OPEN_READ #+(file-append dtc "/bin/fdtget")
                                         "-t" "x" dtb node name))
                       (text (string-trim-right (get-string-all port))))
                  (unless (zero? (close-pipe port)) (error "Cannot read board DT" node name))
                  text))
              (unless (and (string=? (property "/memory@0" "reg") "0 10000000")
                           (string=? (property clock-node "fclk-enable") "8")
                           (string=? (property ethernet-node "assigned-clock-rates") "17d7840"))
                (error "Generic EBAZ4205 DT memory/PHY clock contract changed"))
              ;; Exercise the same property edits made by the crystal boot script.
              (invoke #+(file-append dtc "/bin/fdtput") "-t" "x" dtb
                      clock-node "fclk-enable" "0")
              (invoke #+(file-append dtc "/bin/fdtput") "-d" dtb
                      ethernet-node "assigned-clocks")
              (invoke #+(file-append dtc "/bin/fdtput") "-d" dtb
                      ethernet-node "assigned-clock-rates")
              (unless (string=? (property clock-node "fclk-enable") "0")
                (error "Crystal DT clock adjustment failed"))
              (mkdir-p #$output)
              (install-file dtb #$output)
              (install-file ".config" #$output))))))))
