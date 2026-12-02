(define-module (spartan packages epiphany)
  #:use-module (gnu packages autotools)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages cross-base)
  #:use-module (gnu packages embedded)
  #:use-module (gnu packages gcc)
  #:use-module (gnu packages texinfo)
  #:use-module (guix build-system copy)
  #:use-module (guix build-system gnu)
  #:use-module (guix build-system trivial)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix search-paths)
  #:use-module (guix utils)
  #:use-module (srfi srfi-1)
  #:export (epiphany-binutils epiphany-gcc epiphany-newlib
            epiphany-bsp epiphany-host-libs epiphany-device-libs
            epiphany-toolchain epiphany-sdk epiphany-examples))

(define %epiphany-target "epiphany-elf")

(define (epiphany-patch name)
  (local-file (canonicalize-path
               (search-path %load-path (string-append "spartan/patches/" name)))))

(define (epiphany-example-source)
  (local-file
   (dirname (canonicalize-path
             (search-path %load-path "spartan/files/epiphany/host.c")))
   "epiphany-example" #:recursive? #t))

(define epiphany-libs-source
  (origin
    (method url-fetch)
    (uri "https://codeload.github.com/adapteva/epiphany-libs/tar.gz/237b6cb27460c73bcc39cd648d52d36ab1b39c56")
    (file-name "epiphany-libs-2016.11.tar.gz")
    (sha256 (base32 "1yha6yns569bgg5bgj836k2rz5wbhpldd4p860afyiw3ch2x90gk"))))

(define epiphany-binutils
  (package
    (inherit (cross-binutils %epiphany-target))
    (name "epiphany-binutils")
    (synopsis "GNU assembler, linker and binary tools for Epiphany")))

(define epiphany-gcc
  (let ((base (cross-gcc %epiphany-target #:xgcc gcc-14
                         #:xbinutils epiphany-binutils)))
    (package
      (inherit base)
      (name "epiphany-gcc")
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags flags)
          #~(cons* "--enable-languages=c" "--with-newlib" "--without-headers"
                   (remove (lambda (flag) (string-prefix? "--enable-languages=" flag))
                           #$flags)))))
      (synopsis "GNU C compiler targeting Epiphany bare-metal programs")
      (description
       "This compiler produces Epiphany executables. The epiphany-toolchain
package combines it with the target C library, device libraries and board linker
scripts. The compiler runs on the machine on which the package is installed."))))

(define epiphany-newlib
  (let ((base (make-newlib-arm-none-eabi)))
    (package
      (inherit base)
      (name "epiphany-newlib")
      (source
       (origin
         (inherit (package-source base))
         (patches (list (epiphany-patch "epiphany-newlib-prototypes.patch")))))
      (arguments
       (substitute-keyword-arguments (package-arguments base)
         ((#:configure-flags _)
          #~'("--target=epiphany-elf" "--disable-multilib" "--disable-nls"))
         ((#:phases phases)
          #~(modify-phases #$phases
              (add-after 'unpack 'declare-libgloss-syscalls
                (lambda _
                  (substitute* (find-files "libgloss/epiphany" "\\.c$")
                    (("#include [<\"]syscall.h[>\"]")
                     "#include <syscall.h>\n#include \"epiphany-syscalls.h\""))
                  (substitute* "libgloss/epiphany/epiphany-syscalls.h"
                    (("#define __EPIPHANY_SIM_H_")
                     "#define __EPIPHANY_SIM_H_\n#include <stdint.h>"))
                  ;; The syscall trampoline accepts register words as pointers.
                  (substitute* "libgloss/epiphany/fstat.c"
                    (("asm_syscall \\(fildes,")
                     "asm_syscall ((void *)(intptr_t) fildes,"))
                  (substitute* "libgloss/epiphany/lseek.c"
                    (("asm_syscall \\(fildes, offset, whence,")
                     "asm_syscall ((void *)(intptr_t) fildes, (void *)(intptr_t) offset, (void *)(intptr_t) whence,"))
                  (substitute* "libgloss/epiphany/_isatty.c"
                    (("#include <errno.h>")
                     "#include <errno.h>\nextern int _fstat(int, struct stat *);"))))))
         ((#:tests? _ #f) #f)
         ((#:strip-binaries? _ #t) #f)))
      (native-inputs (list epiphany-binutils epiphany-gcc texinfo))
      (synopsis "Newlib C library and startup code for Epiphany"))))

(define epiphany-bsp
  (package
    (name "epiphany-bsp")
    (version "2016.11")
    (source epiphany-libs-source)
    (build-system copy-build-system)
    (arguments
     (list
      #:install-plan #~'(("bsps/" "share/epiphany/bsps/"))
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'install 'select-parallella-board
            (lambda _
              (let ((bsps (string-append #$output "/share/epiphany/bsps")))
                (delete-file (string-append bsps "/Makemodule.am"))
                (unless (file-exists? (string-append bsps "/current"))
                  (symlink "parallella_E16G3_1GB" (string-append bsps "/current")))))))))
    (native-search-paths
     (list (search-path-specification
             (variable "EPIPHANY_HDF")
             (files '("share/epiphany/bsps/current/platform.hdf"))
             (file-type 'regular)
             (separator #f))))
    (home-page "https://github.com/adapteva/epiphany-libs")
    (synopsis "Epiphany board descriptions and linker scripts")
    (description
     "Board support files for Epiphany applications, including the Parallella
E16G3 1GB hardware description and internal, fast and legacy linker scripts.")
    (license license:gpl3+)))

(define epiphany-host-libs
  (package
    (name "epiphany-host-libs")
    (version "2016.11")
    (source
     (origin
       (inherit epiphany-libs-source)
       (patches (list (epiphany-patch "epiphany-host-compat.patch")))))
    (build-system gnu-build-system)
    (arguments
     (list
      #:configure-flags #~'("--disable-elib" "CFLAGS=-O2 -g -fcommon")
      #:phases
      #~(modify-phases %standard-phases
          (add-before 'bootstrap 'separate-device-configuration
            (lambda _
              ;; The upstream configure script unconditionally configures the
              ;; Epiphany subproject even when --disable-elib is selected.
              (substitute* "configure.ac" (("AX_CONFIG_DIR\\(\\[e-lib\\]\\)") ""))
              (substitute* "bootstrap"
                (("\\(echo bootstrapping e-lib/.*") ""))))
          (add-after 'unpack 'default-board-description
            (lambda _
              (substitute* "e-hal/src/epiphany-hal.c"
                (("esdk_env = getenv\\(esdk_path\\);")
                 (string-append "esdk_env = getenv(esdk_path);\n"
                                "if (!esdk_env) esdk_env = \""
                                #$(file-append epiphany-bsp "/share/epiphany") "\";"))
                (("strncpy\\(hdf_dfl, esdk_env, sizeof\\(hdf_dfl\\)\\);")
                 "snprintf(hdf_dfl, sizeof(hdf_dfl), \"%s\", esdk_env);"))))
          (add-after 'install 'install-pkg-config
            (lambda _
              (mkdir-p (string-append #$output "/lib/pkgconfig"))
              (call-with-output-file (string-append #$output "/lib/pkgconfig/epiphany-hal.pc")
                (lambda (port)
                  (format port "prefix=~a~%libdir=${prefix}/lib~%includedir=${prefix}/include~%~%Name: epiphany-hal~%Description: Epiphany host access and program loader~%Version: 2016.11~%Libs: -L${libdir} -le-hal -le-loader -le-xml~%Cflags: -I${includedir}~%" #$output))))))))
    (native-inputs (list autoconf automake libtool autoconf-archive))
    (propagated-inputs (list epiphany-bsp))
    (home-page "https://github.com/adapteva/epiphany-libs")
    (synopsis "Epiphany host libraries, program loader and diagnostic tools")
    (description
     "The host-side Epiphany SDK components: e-hal, e-loader, e-server and
diagnostic utilities. They communicate with the Epiphany Linux driver through
/dev/epiphany/mesh0. The installed board description is the default when no SDK
environment variables are supplied.")
    (license (list license:lgpl3+ license:gpl3+ license:expat))))

(define epiphany-device-libs
  (package
    (name "epiphany-device-libs")
    (version "2016.11")
    (source epiphany-libs-source)
    (build-system gnu-build-system)
    (arguments
     (list
      #:strip-binaries? #f
      #:configure-flags
      #~(list "--host=epiphany-elf"
              (string-append "--prefix=" #$output "/epiphany-elf")
              "CC=epiphany-elf-gcc" "AR=epiphany-elf-ar" "RANLIB=epiphany-elf-ranlib"
              (string-append "CFLAGS=-O2 -g -fcommon -isystem "
                             #$(file-append epiphany-newlib "/epiphany-elf/include")
                             " -B" #$(file-append epiphany-newlib "/epiphany-elf/lib/")))
      #:phases
      #~(modify-phases %standard-phases
          (add-before 'bootstrap 'enter-device-library
            (lambda _ (chdir "e-lib"))))))
    (native-inputs (list epiphany-gcc epiphany-binutils autoconf automake))
    (home-page "https://github.com/adapteva/epiphany-libs")
    (synopsis "Device-side Epiphany multicore support library")
    (description
     "The e-lib library provides Epiphany core identification, DMA, timers,
interrupts, shared memory and synchronization. It is compiled for the Epiphany
cores, independently of the Linux host's architecture.")
    (license license:lgpl3+)))

(define epiphany-toolchain
  (package
    (name "epiphany-toolchain")
    (version (package-version epiphany-gcc))
    (source #f)
    (build-system trivial-build-system)
    (arguments
     (list
      #:modules '((guix build union) (guix build utils))
      #:builder
      #~(begin
          (use-modules (guix build union) (guix build utils))
          (mkdir-p #$output)
          ;; Publish tools and target data, keeping the compilers' private host
          ;; libraries/headers out of the native compiler's profile namespace.
          (union-build (string-append #$output "/bin")
                       (list #$(file-append epiphany-gcc "/bin")
                             #$(file-append epiphany-binutils "/bin")))
          (union-build (string-append #$output "/epiphany-elf")
                       (list #$(file-append epiphany-newlib "/epiphany-elf")
                             #$(file-append epiphany-device-libs "/epiphany-elf")))
          (mkdir-p (string-append #$output "/share"))
          (symlink #$(file-append epiphany-bsp "/share/epiphany")
                   (string-append #$output "/share/epiphany"))
          ;; Embed target-only include/library/startup paths. Host C headers
          ;; remain separate, even in a shell that also contains a native GCC.
          (delete-file (string-append #$output "/bin/epiphany-elf-gcc"))
          (call-with-output-file (string-append #$output "/bin/epiphany-elf-gcc")
            (lambda (port)
              (format port "#!~a~%exec ~a -B~a -B~a -isystem ~a -isystem ~a -L~a \"$@\"~%"
                      #$(file-append bash-minimal "/bin/sh")
                      #$(file-append epiphany-gcc "/bin/epiphany-elf-gcc")
                      #$(file-append epiphany-newlib "/epiphany-elf/lib/")
                      (string-append #$epiphany-gcc:lib "/lib/gcc/epiphany-elf/"
                                     #$(package-version epiphany-gcc) "/")
                      #$(file-append epiphany-newlib "/epiphany-elf/include")
                      #$(file-append epiphany-device-libs "/epiphany-elf/include")
                      #$(file-append epiphany-device-libs "/epiphany-elf/lib"))))
          (chmod (string-append #$output "/bin/epiphany-elf-gcc") #o555)
          (for-each
           (lambda (tool)
             (symlink (string-append "epiphany-elf-" tool)
                      (string-append #$output "/bin/e-" tool)))
           '("gcc" "as" "ld" "ar" "nm" "objcopy" "objdump" "readelf" "size" "strip")))))
    (propagated-inputs (list epiphany-bsp))
    (home-page "https://www.adapteva.com/epiphany/epiphany-sdk/")
    (synopsis "Complete C toolchain for Epiphany cores")
    (description
     "GNU C and binary tools, Newlib, the e-lib device library and board linker
scripts for Epiphany. Commands use the epiphany-elf- prefix; e-gcc and e-objcopy
aliases support existing SDK examples.")
    (license (list license:gpl3+ license:lgpl3+ (package-license epiphany-newlib)))))

(define epiphany-sdk
  (package
    (name "epiphany-sdk")
    (version "2016.11")
    (source #f)
    (build-system trivial-build-system)
    (arguments (list #:builder #~(mkdir #$output)))
    (propagated-inputs (list epiphany-toolchain epiphany-host-libs))
    (home-page "https://github.com/adapteva/epiphany-sdk")
    (synopsis "Epiphany compiler, device libraries and Linux host tools")
    (description
     "An opt-in development environment combining the Epiphany C toolchain
with the Linux-side libraries and diagnostic tools.")
    (license (list license:gpl3+ license:lgpl3+))))

(define epiphany-examples
  (package
    (name "epiphany-examples")
    (version "2016.11")
    (source
     (origin
       (method url-fetch)
       (uri "https://codeload.github.com/adapteva/epiphany-examples/tar.gz/440348c7c2365a5e86f9082cd9427615211db3bd")
       (file-name "epiphany-examples-2016.11.tar.gz")
       (sha256 (base32 "039b0x5c9w9xy8wp7n6ikyhs0hlkrz5rpj964y4r8pnwbyc4sf2n"))))
    (build-system copy-build-system)
    (arguments
     (list #:install-plan #~'(("." "share/epiphany/examples"))
           #:phases
           #~(modify-phases %standard-phases
               (add-after 'install 'install-guix-example
                 (lambda _
                   (copy-recursively #$(epiphany-example-source)
                                     (string-append #$output "/share/epiphany/examples/guix")))))))
    (home-page "https://github.com/adapteva/epiphany-examples")
    (synopsis "Epiphany SDK programming examples and tests")
    (description
     "Source examples for the Epiphany SDK, including host/device hello world,
matrix multiplication, DMA, multicore synchronization and hardware tests.")
    (license (list license:gpl3+ license:cc0))))
