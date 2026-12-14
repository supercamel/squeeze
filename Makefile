BUILD := build
GI_SCANNER ?= g-ir-scanner
PKGS := gio-2.0 libnghttp2
SOURCES := native/session.cpp native/http2.cpp
CXXFLAGS ?= -O2 -g
HARDEN := -fstack-protector-strong -fstack-clash-protection -D_FORTIFY_SOURCE=3 \
          -D_GLIBCXX_ASSERTIONS -Wformat=2 -Werror=format-security \
          -Wl,-z,relro,-z,now,-z,defs,-z,noexecstack
ifdef QUICHE
SOURCES += native/http3.cpp
QUICHE_DEPS := $(QUICHE)/include/quiche.h $(QUICHE)/target/release/libquiche.so
QUICHE_FLAGS := -DWITH_QUICHE -I$(QUICHE)/include -L$(QUICHE)/target/release -lquiche -Wl,-rpath,'$$ORIGIN'
endif

.PHONY: all clean test check-deps hybrid check-hybrid FORCE
all: $(BUILD)/SqMux-1.0.typelib
$(BUILD)/config: FORCE
	mkdir -p $(BUILD)
	@echo "$(QUICHE) $(CXX) $(CXXFLAGS)" | cmp -s - $@ || echo "$(QUICHE) $(CXX) $(CXXFLAGS)" > $@
$(BUILD)/libsqmux.so: $(BUILD)/config $(SOURCES) $(QUICHE_DEPS) native/sq-mux.h native/codec.hpp Makefile
	mkdir -p $(BUILD)
	$(CXX) -std=c++17 -shared -fPIC -Wall -Wextra $(HARDEN) $(CXXFLAGS) -o $@ $(SOURCES) $$(pkg-config --cflags --libs $(PKGS)) $(QUICHE_FLAGS)
ifdef QUICHE
	cp $(QUICHE)/target/release/libquiche.so $(BUILD)/libquiche.so.0
endif
$(BUILD)/SqMux-1.0.gir: $(BUILD)/libsqmux.so
	LD_LIBRARY_PATH="$(CURDIR)/$(BUILD)$${LD_LIBRARY_PATH:+:$$LD_LIBRARY_PATH}" $(GI_SCANNER) --warn-all --namespace=SqMux --nsversion=1.0 --identifier-prefix=SqMux --symbol-prefix=sq_mux \
	    --include=Gio-2.0 --pkg=gio-2.0 -L$(BUILD) --library=sqmux --output=$@ native/sq-mux.h
$(BUILD)/SqMux-1.0.typelib: $(BUILD)/SqMux-1.0.gir
	g-ir-compiler $< -o $@
hybrid check-hybrid: export PATH := $(CURDIR)/.venv/bin:$(PATH)
hybrid:
	./tools/build-hybrid-tls.sh
check-hybrid:
	./tests/hybrid.sh
check-deps:
	./tools/check-deps.sh
test:
	./tests/run.sh
clean:
	$(RM) $(BUILD)/libsqfront.so $(BUILD)/SqFront-1.0.gir $(BUILD)/SqFront-1.0.typelib
	$(RM) $(BUILD)/squeeze-config $(BUILD)/libsqguard.so $(BUILD)/test-guard $(BUILD)/SqGuard-1.0.gir $(BUILD)/SqGuard-1.0.typelib
	$(RM) $(WIN_BUILD)/host/config $(WIN_BUILD)/host/libsqmux.so $(WIN_BUILD)/host/SqMux-1.0.gir
	$(RM) $(WIN_BUILD)/quiche.dll $(WIN_BUILD)/libsqwin.dll $(WIN_BUILD)/libsqmux.dll $(WIN_BUILD)/SqWin-1.0.gir $(WIN_BUILD)/SqWin-1.0.typelib $(WIN_BUILD)/SqMux-1.0.gir $(WIN_BUILD)/SqMux-1.0.typelib
	$(RM) $(BUILD)/config $(BUILD)/libsqmux.so $(BUILD)/libquiche.so.0 \
	    $(BUILD)/SqMux-1.0.gir $(BUILD)/SqMux-1.0.typelib \
	    $(BUILD)/test-codec $(BUILD)/test-session \
	    $(BUILD)/test-codec-sanitized $(BUILD)/test-session-sanitized

# Run from a MinGW shell or set WIN_CXX and WIN_PKG_CONFIG for a cross SDK.
# The scanner only reads declarations, so it can run on the build host.
WIN_CXX ?= x86_64-w64-mingw32-g++
WIN_PKG_CONFIG ?= pkg-config
WIN_BUILD := $(BUILD)/windows
.PHONY: windows-workers
windows-workers: $(WIN_BUILD)/SqWin-1.0.typelib $(WIN_BUILD)/libsqwin.dll
$(WIN_BUILD)/libsqwin.dll: native/windows.cpp native/sq-win.h Makefile
	mkdir -p $(WIN_BUILD)
	$(WIN_CXX) -std=c++17 -O2 -Wall -Wextra -Werror -shared -static-libgcc -static-libstdc++ -o $@ $< $$($(WIN_PKG_CONFIG) --cflags --libs gio-windows-2.0) -ladvapi32 -lws2_32
$(WIN_BUILD)/SqWin-1.0.gir: native/sq-win.h Makefile
	mkdir -p $(WIN_BUILD)
	$(GI_SCANNER) --header-only --warn-all --warn-error --namespace=SqWin --nsversion=1.0 --identifier-prefix=SqWin --symbol-prefix=sq_win --include=Gio-2.0 --pkg=gio-2.0 --output=$@ $<
$(WIN_BUILD)/SqWin-1.0.typelib: $(WIN_BUILD)/SqWin-1.0.gir
	g-ir-compiler --shared-library=libsqwin.dll $< -o $@

# SqMux uses fixed-width GI signatures on both platforms. A cross build can
# reuse the GIR scanned from the host library, with the DLL name substituted.
WIN_SOURCES := native/session.cpp native/http2.cpp
WIN_MUX_FLAGS :=
ifdef WIN_QUICHE
WIN_SOURCES += native/http3.cpp
WIN_QUICHE_LIB ?= $(WIN_QUICHE)/target/x86_64-pc-windows-gnu/release
WIN_MUX_FLAGS += -DWITH_QUICHE -I$(WIN_QUICHE)/include -L$(WIN_QUICHE_LIB) -lquiche -lbcrypt -lws2_32
endif
.PHONY: windows-mux
windows-mux: $(WIN_BUILD)/SqMux-1.0.typelib
$(WIN_BUILD)/libsqmux.dll: $(WIN_SOURCES) native/codec.hpp native/sq-mux.h Makefile FORCE
	mkdir -p $(WIN_BUILD)
	$(WIN_CXX) -std=c++17 -O2 -Wall -Wextra -shared -static-libgcc -static-libstdc++ -o $@ $(WIN_SOURCES) $$($(WIN_PKG_CONFIG) --cflags --libs $(PKGS)) $(WIN_MUX_FLAGS)
ifdef WIN_QUICHE
	cp $(WIN_QUICHE_LIB)/quiche.dll $(WIN_BUILD)/
endif
ifeq ($(OS),Windows_NT)
$(WIN_BUILD)/SqMux-1.0.gir: $(WIN_BUILD)/libsqmux.dll
	PATH="$(CURDIR)/$(WIN_BUILD):$$PATH" $(GI_SCANNER) --warn-all --namespace=SqMux --nsversion=1.0 --identifier-prefix=SqMux --symbol-prefix=sq_mux --include=Gio-2.0 --pkg=gio-2.0 -L$(WIN_BUILD) --library=sqmux --output=$@ native/sq-mux.h
else
$(WIN_BUILD)/SqMux-1.0.gir: native/sq-mux.h native/session.cpp Makefile
	$(MAKE) BUILD=$(WIN_BUILD)/host QUICHE= $(WIN_BUILD)/host/SqMux-1.0.gir
	cp $(WIN_BUILD)/host/SqMux-1.0.gir $@
endif
$(WIN_BUILD)/SqMux-1.0.typelib: $(WIN_BUILD)/SqMux-1.0.gir $(WIN_BUILD)/libsqmux.dll
	g-ir-compiler --shared-library=libsqmux.dll $< -o $@

# Optional Linux syscall allowlist, independent of the HTTP/2 and HTTP/3 bridge.
.PHONY: guard
guard: $(BUILD)/libsqguard.so $(BUILD)/SqGuard-1.0.typelib
$(BUILD)/libsqguard.so: native/guard.cpp native/sq-guard.h Makefile
	mkdir -p $(BUILD)
	$(CXX) $(CPPFLAGS) -std=c++17 -shared -fPIC -Wall -Wextra -Werror $(HARDEN) $(CXXFLAGS) -o $@ $< $$(pkg-config --cflags --libs glib-2.0) -lseccomp
$(BUILD)/SqGuard-1.0.gir: native/sq-guard.h Makefile
	mkdir -p $(BUILD)
	$(GI_SCANNER) --header-only --warn-all --warn-error --namespace=SqGuard --nsversion=1.0 --identifier-prefix=SqGuard --symbol-prefix=sq_guard --include=GLib-2.0 --pkg=glib-2.0 --output=$@ $<
$(BUILD)/SqGuard-1.0.typelib: $(BUILD)/SqGuard-1.0.gir
	g-ir-compiler --shared-library=libsqguard.so $< -o $@
.PHONY: check-guard
check-guard: guard $(BUILD)/test-guard
	@set -eu; tmp=$$(mktemp); trap 'rm -f "$$tmp"' EXIT; printf test > "$$tmp"; \
	for mode in read-only preloaded; do $(BUILD)/test-guard "$$mode" "$$tmp"; done
$(BUILD)/test-guard: tests/guard.cpp $(BUILD)/libsqguard.so
	$(CXX) -std=c++17 -Wall -Wextra -Werror $(HARDEN) -o $@ $< -pthread -L$(BUILD) -lsqguard -Wl,-rpath,'$$ORIGIN' $$(pkg-config --cflags --libs glib-2.0)

# Linux service configuration is evaluated outside the listening process.
.PHONY: service
service: all guard $(BUILD)/SqFront-1.0.typelib $(BUILD)/squeeze-config
$(BUILD)/squeeze-config: native/config.cpp Makefile
	mkdir -p $(BUILD)
	$(CXX) -std=c++17 -Wall -Wextra $(HARDEN) $(CXXFLAGS) -Wl,-rpath,'$$ORIGIN' -o $@ $< $$(pkg-config --cflags --libs sqgi)

$(BUILD)/libsqfront.so: native/front.cpp native/sq-front.h Makefile
	mkdir -p $(BUILD)
	$(CXX) -std=c++17 -shared -fPIC -Wall -Wextra -Werror $(HARDEN) $(CXXFLAGS) -o $@ $< $$(pkg-config --cflags --libs gio-2.0 openssl)
$(BUILD)/SqFront-1.0.gir: native/sq-front.h Makefile
	mkdir -p $(BUILD)
	$(GI_SCANNER) --header-only --warn-all --warn-error --namespace=SqFront --nsversion=1.0 --identifier-prefix=SqFront --symbol-prefix=sq_front --include=Gio-2.0 --pkg=gio-2.0 --output=$@ $<
$(BUILD)/SqFront-1.0.typelib: $(BUILD)/SqFront-1.0.gir $(BUILD)/libsqfront.so
	g-ir-compiler --shared-library=libsqfront.so $< -o $@
