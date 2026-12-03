;; Compile the actual board DT and hardware drivers, without realizing a
;; complete raw image or depending on access to a physical phone.
(use-modules (gnu packages bootloaders) (guix packages) (guix gexp) (guix utils)
             (spartan packages pinephone))

(package
  (inherit linux-pinephone)
  (name "pinephone-kernel-check")
  (native-inputs (modify-inputs (package-native-inputs linux-pinephone) (prepend dtc)))
  (arguments
   (substitute-keyword-arguments (package-arguments linux-pinephone)
     ((#:phases phases)
      #~(modify-phases #$phases
          (replace 'build
            (lambda* (#:key make-flags #:allow-other-keys)
              (apply invoke "make" "-j4" "allwinner/sun50i-a64-pinephone-1.2.dtb" make-flags)
              (apply invoke "make" "-j4"
                     "drivers/input/keyboard/pinephone-keyboard.o"
                     "drivers/power/supply/ip5xxx_power.o"
                     "drivers/misc/ppkb-manager.o"
                     "drivers/net/wireless/realtek/rtw88/"
                     "drivers/net/usb/qmi_wwan.o"
                     "drivers/usb/serial/option.o"
                     "drivers/mmc/host/sunxi-mmc.o"
                     make-flags)))
          (replace 'install
            (lambda _
              (use-modules (ice-9 popen) (ice-9 textual-ports))
              (define dtb "arch/arm64/boot/dts/allwinner/sun50i-a64-pinephone-1.2.dtb")
              (define (property node name)
                (let* ((port (open-pipe* OPEN_READ #+(file-append dtc "/bin/fdtget")
                                         dtb node name))
                       (text (string-trim-right (get-string-all port))))
                  (unless (zero? (close-pipe port)) (error "Cannot read PinePhone DT" node name))
                  text))
              (unless (and (string-contains (property "/" "compatible") "pine64,pinephone-1.2")
                           (string=? (property "/soc/i2c@1c2b400/keyboard@15" "compatible")
                                     "pine64,pinephone-keyboard")
                           (string=? (property "/soc/i2c@1c2b400/keyboard@15/i2c/charger@75" "compatible")
                                     "injoinic,ip5209"))
                (error "PinePhone keyboard/charger DT support changed"))
              (when (zero? (system* #+(file-append dtc "/bin/fdtget")
                                   "-p" dtb "/soc/serial@1c28c00/modem"))
                (error "Kernel modem driver would conflict with eg25-manager"))
              (mkdir-p #$output)
              (install-file dtb #$output)
              (install-file ".config" #$output))))))))
