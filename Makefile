GUIX ?= guix
GUIX_LOAD_FLAGS ?=
SYSTEM ?= aarch64-linux
IMAGE ?= rpi3-barebones-raw-image
TESTS := $(sort $(wildcard tests/*.scm))

.PHONY: check check-image check-discovery check-image-derivation
.PHONY: check-image-armhf check-image-a53 check-image-aarch64 check-image-rpi5
.PHONY: check-image-parallella check-discovery-parallella check-parallella-kernel
.PHONY: check-epiphany-sdk
.PHONY: check-image-ebaz4205 check-discovery-ebaz4205 check-ebaz4205-assets check-ebaz4205-kernel
.PHONY: check-image-pinephone check-discovery-pinephone check-pinephone-kernel check-pinephone-packages check-pinephone-bootstrap
.PHONY: check-phosh check-phosh-audio check-phosh-phone check-phone-apps
.PHONY: check-pinephone-keyboard check-phone-apps-runtime
.PHONY: check-firefox-mobile check-mobile-time check-mmsd
.PHONY: check-pinephone-efs-recovery check-pinephone-stock-firmware

# GUIX_LOAD_FLAGS permits a pinned Nonguix checkout when developing without an
# installed channel profile, e.g. make check GUIX_LOAD_FLAGS='-L ../nonguix'.
check:
	@set -eu; for test in $(TESTS); do \
		$(GUIX) repl -L modules $(GUIX_LOAD_FLAGS) "$$test"; \
	done

# Check the native graph's next build stage without realizing graft inputs.
check-image: check-image-armhf check-image-a53 check-image-aarch64 check-image-rpi5 check-image-parallella check-image-ebaz4205 check-image-pinephone

check-image-armhf:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=armhf-linux \
		--image-type=rpi2-raw --dry-run \
		-e '(@ (gnu system images raspberrypi) rpi2-barebones-os)'

check-image-a53:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=aarch64-linux \
		--image-type=rpi-raw --dry-run \
		-e '(@ (gnu system images raspberrypi) rpi3-barebones-os)'

check-image-aarch64:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=aarch64-linux \
		--image-type=rpi4-raw --dry-run \
		-e '(@ (gnu system images raspberrypi) rpi4-barebones-os)'

check-image-rpi5:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=aarch64-linux \
		--image-type=rpi5-raw --dry-run \
		-e '(@ (gnu system images raspberrypi) rpi5-barebones-os)'

# Explicit image values also work from an uninstalled -L checkout. Named image
# discovery enumerates installed channels, not arbitrary load-path modules.
check-image-parallella:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=armhf-linux --dry-run \
		-e '(@ (gnu system images parallella) parallella-barebones-raw-image)'
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=armhf-linux --dry-run \
		-e '(@ (gnu system images parallella) parallella-headless-barebones-raw-image)'

check-discovery-parallella:
	$(GUIX) system image $(GUIX_LOAD_FLAGS) --system=armhf-linux --image-type=parallella-raw --dry-run \
		-e '(@ (gnu system images parallella) parallella-barebones-os)'
	$(GUIX) system image $(GUIX_LOAD_FLAGS) --system=armhf-linux --image-type=parallella-headless-raw --dry-run \
		-e '(@ (gnu system images parallella) parallella-headless-barebones-os)'

check-parallella-kernel:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --target=arm-linux-gnueabihf \
		--no-grafts -f ci/parallella-kernel-check.scm

check-epiphany-sdk:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/epiphany-sdk-check.scm

check-image-ebaz4205:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=armhf-linux --dry-run \
		-e '(@ (gnu system images ebaz4205) ebaz4205-barebones-raw-image)'
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=armhf-linux --dry-run \
		-e '(@ (gnu system images ebaz4205) ebaz4205-with-crystal-barebones-raw-image)'

check-discovery-ebaz4205:
	$(GUIX) system image $(GUIX_LOAD_FLAGS) --system=armhf-linux --image-type=ebaz4205-raw --dry-run \
		-e '(@ (gnu system images ebaz4205) ebaz4205-barebones-os)'
	$(GUIX) system image $(GUIX_LOAD_FLAGS) --system=armhf-linux --image-type=ebaz4205-with-crystal-raw --dry-run \
		-e '(@ (gnu system images ebaz4205) ebaz4205-with-crystal-barebones-os)'

check-ebaz4205-assets:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/ebaz4205-assets-check.scm

check-ebaz4205-kernel:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --target=arm-linux-gnueabihf \
		--no-grafts -f ci/ebaz4205-kernel-check.scm

check-image-pinephone:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=aarch64-linux --dry-run \
		-e '(@ (gnu system images pinephone) pinephone-barebones-raw-image)'

check-discovery-pinephone:
	$(GUIX) system image $(GUIX_LOAD_FLAGS) --system=aarch64-linux --image-type=pinephone-raw --dry-run \
		-e '(@ (gnu system images pinephone) pinephone-barebones-os)'

check-pinephone-kernel:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --target=aarch64-linux-gnu \
		--no-grafts -f ci/pinephone-kernel-check.scm

check-pinephone-bootstrap:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/pinephone-bootstrap-check.scm

check-pinephone-packages:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts \
		-e '(@ (spartan packages pinephone) u-boot-pinephone)' \
		-e '(@ (spartan packages pinephone) eg25-manager)' \
		-e '(@ (spartan packages pinephone) pinephone-modem-firmware)' \
		-e '(@ (spartan packages pinephone) pinephone-modem-stock-firmware)' \
		-e '(@ (spartan packages pinephone) pinephone-modem-efs-recovery)' \
		-e '(@ (spartan packages phosh) phosh)'

check-pinephone-efs-recovery:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts \
		-e '(@ (spartan packages pinephone) pinephone-modem-efs-recovery)'

check-pinephone-stock-firmware:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts \
		-e '(@ (spartan packages pinephone) pinephone-modem-stock-firmware)'

check-phosh: check-phosh-audio
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/phosh-check.scm

check-phosh-audio:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/phosh-audio-check.scm

check-phosh-phone:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/phosh-phone-check.scm

check-pinephone-keyboard:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/pinephone-keyboard-check.scm

check-phone-apps-runtime:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/phone-apps-runtime-check.scm

check-firefox-mobile:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/firefox-mobile-check.scm

check-mobile-time:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/mobile-time-check.scm

check-mmsd:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts -f ci/mmsd-check.scm

check-phone-apps:
	$(GUIX) build -L modules $(GUIX_LOAD_FLAGS) --no-grafts \
		-e '(@ (spartan packages phone-apps) chatty-mobile)' \
		-e '(@ (spartan packages phone-apps) calls-mobile)' \
		-e '(@ (spartan packages phone-apps) gnome-contacts)' \
		-e '(@ (spartan packages phone-apps) portfolio-mobile)' \
		-e '(@ (spartan packages phone-apps) megapixels-mobile)'

# Exercise named discovery from an installed channel profile (as CI does).
check-discovery:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=$(SYSTEM) \
		--image-type=rpi-raw --dry-run \
		-e '(@ (gnu system images raspberrypi) rpi3-barebones-os)'

# Integration check: graft analysis can build custom Guix/Shepherd prerequisites.
# Requires native/offloaded/emulated AArch64 execution for those cache misses.
check-image-derivation:
	$(GUIX) system image -L modules $(GUIX_LOAD_FLAGS) --system=$(SYSTEM) \
		--derivation -e '(@ (gnu system images raspberrypi) $(IMAGE))'
