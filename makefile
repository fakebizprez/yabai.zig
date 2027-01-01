FRAMEWORK_PATH = -F/System/Library/PrivateFrameworks
FRAMEWORK      = -framework Carbon -framework Cocoa -framework CoreServices -framework CoreVideo -framework SkyLight
CLI_FLAGS      =
# The commit the binary is built from, printed by --version as "+<commit>", with
# "-dirty" when tracked files differ from it. Empty outside a git checkout;
# `make GIT_COMMIT=` builds without it.
ifndef GIT_COMMIT
GIT_COMMIT    := $(shell c=$$(git rev-parse --short=7 HEAD 2>/dev/null) || exit 0; [ -z "$$(git status --porcelain --untracked-files=no 2>/dev/null)" ] || c="$$c-dirty"; echo "$$c")
endif
VERSION_FLAGS  = -DBUILD_COMMIT=\"$(GIT_COMMIT)\"
BUILD_FLAGS    = -std=c11 -Wall -Wextra -g -O0 -fvisibility=hidden -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
BUILD_PATH     = ./bin
DOC_PATH       = ./doc
SCRIPT_PATH    = ./scripts
ASSET_PATH     = ./assets
SMP_PATH       = ./examples
ARCH_PATH      = ./archive
OSAX_SRC       = ./src/osax/payload_bin.c ./src/osax/loader_bin.c
ZIG_SRC        = ./zig/abi.zig ./zig/geometry.zig ./zig/message.zig ./zig/view.zig ./zig/util.zig ./zig/rule.zig ./zig/window.zig ./zig/display.zig ./zig/mouse.zig
ZIG_OBJ        = ./zig/zig-geometry.o ./zig/zig-message.o ./zig/zig-view.o ./zig/zig-util.o ./zig/zig-rule.o ./zig/zig-window.o ./zig/zig-display.o ./zig/zig-mouse.o
ZIG_STAMP      = ./zig/bin/build.stamp
YABAI_SRC      = ./src/manifest.m $(OSAX_SRC) $(ZIG_OBJ)
# manifest.m textually includes every other source, so all of them are prerequisites
YABAI_DEPS     = $(shell find ./src -name '*.[chm]' -not -path './src/osax/*')
OSAX_PATH      = ./src/osax
INFO_PLIST     = $(ASSET_PATH)/Info.plist
BINS           = $(BUILD_PATH)/yabai-zig

.PHONY: all asan tsan install man icon archive sign clean-build clean

all: clean-build $(BINS)

asan: BUILD_FLAGS=-std=c11 -Wall -Wextra -g -O0 -fvisibility=hidden -fsanitize=address,undefined -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
asan: clean-build $(BINS)

tsan: BUILD_FLAGS=-std=c11 -Wall -Wextra -g -O0 -fvisibility=hidden -fsanitize=thread,undefined -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
tsan: clean-build $(BINS)

install: BUILD_FLAGS=-std=c11 -Wall -Wextra -DNDEBUG -O3 -fvisibility=hidden -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
install: clean-build $(BINS)

$(OSAX_SRC): $(OSAX_PATH)/loader.m $(OSAX_PATH)/payload.m $(OSAX_PATH)/arm64_payload.m $(OSAX_PATH)/x64_payload.m $(OSAX_PATH)/common.h ./src/misc/hashtable.h
	xcrun clang $(OSAX_PATH)/payload.m -shared -fPIC -O3 -mmacosx-version-min=11.0 -arch x86_64 -arch arm64e -o $(OSAX_PATH)/payload $(FRAMEWORK_PATH) -framework SkyLight -framework Foundation -framework Carbon
	xcrun clang $(OSAX_PATH)/loader.m -O3 -mmacosx-version-min=11.0 -arch x86_64 -arch arm64e -o $(OSAX_PATH)/loader -framework Cocoa
	xxd -i -a $(OSAX_PATH)/payload $(OSAX_PATH)/payload_bin.c
	xxd -i -a $(OSAX_PATH)/loader $(OSAX_PATH)/loader_bin.c
	rm -f $(OSAX_PATH)/payload
	rm -f $(OSAX_PATH)/loader

man:
	asciidoctor -b manpage $(DOC_PATH)/yabai-zig.asciidoc -o $(DOC_PATH)/yabai-zig.1

icon:
	python3 $(SCRIPT_PATH)/seticon.py $(ASSET_PATH)/icon/2x/icon-512px@2x.png $(BUILD_PATH)/yabai-zig

archive: man install sign icon
	rm -rf $(ARCH_PATH)
	mkdir -p $(ARCH_PATH)
	cp -r $(BUILD_PATH) $(ARCH_PATH)/
	cp -r $(DOC_PATH) $(ARCH_PATH)/
	cp -r $(SMP_PATH) $(ARCH_PATH)/
	tar -cvzf $(BUILD_PATH)/$(shell $(BUILD_PATH)/yabai-zig --version).tar.gz $(ARCH_PATH)
	rm -rf $(ARCH_PATH)

sign:
	codesign -fs "yabai-zig-cert" $(BUILD_PATH)/yabai-zig

clean-build:
	rm -rf $(BUILD_PATH)

clean: clean-build
	rm -f $(OSAX_SRC)
	rm -rf ./zig/bin ./zig/zig-*.o

# One build.sh run writes every Zig object; the stamp keeps make -j from
# starting one run per object (make 3.81 has no grouped targets).
$(ZIG_OBJ): $(ZIG_STAMP) ;

$(ZIG_STAMP): $(ZIG_SRC) ./src/zig_abi.h ./zig/build.sh ./zig/ZIG_VERSION
	./zig/build.sh
	touch $@

$(BUILD_PATH)/yabai-zig: $(YABAI_SRC) $(YABAI_DEPS) $(INFO_PLIST)
	mkdir -p $(BUILD_PATH)
	xcrun clang $(YABAI_SRC) $(BUILD_FLAGS) $(VERSION_FLAGS) $(CLI_FLAGS) $(FRAMEWORK_PATH) $(FRAMEWORK) -o $@
	codesign -fs - $@
