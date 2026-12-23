export MACOSX_DEPLOYMENT_TARGET = 15.0
BUILD = .build
NTFS = $(BUILD)/ntfs
LIB = $(NTFS)/libntfs-3g/.libs/libntfs-3g.a
CORE = Sources/Transfer.swift Sources/Drives.swift Sources/Destination.swift
OBJECTS = $(BUILD)/NTFS.o $(BUILD)/Descriptor.o $(LIB)
FLAGS = -target $(shell uname -m)-apple-macosx$(MACOSX_DEPLOYMENT_TARGET) -O -module-cache-path $(BUILD)/Modules -import-objc-header Sources/Bridge.h
APP = Portage.app/Contents
SHA = dc40c20fbfc559629155980c58e71e3565a127775129715e765e6ec940f5b774

.PHONY: all test device-test
all: $(APP)/_CodeSignature/CodeResources
	codesign --verify --strict --deep Portage.app

$(LIB): vendor/ntfs-3g.tgz vendor/ntfs-3g-short-names.patch
	echo "$(SHA)  $<" | shasum -a 256 -c -
	mkdir -p $(NTFS)
	tar -xzf $< --strip-components=1 -C $(NTFS)
	patch -d $(NTFS) -p1 < vendor/ntfs-3g-short-names.patch
	cd $(NTFS) && ./configure --disable-ntfs-3g --disable-shared --enable-static --disable-plugins --disable-nfconv --disable-dependency-tracking
	$(MAKE) -j6 -C $(NTFS)/libntfs-3g

$(BUILD)/NTFS.o: Sources/NTFS.c Sources/Bridge.h $(LIB)
	clang -std=gnu23 -DHAVE_CONFIG_H -I$(NTFS) -I$(NTFS)/include/ntfs-3g -O2 -Wall -c $< -o $@

$(BUILD)/Descriptor.o: Sources/Descriptor.c Sources/Bridge.h
	mkdir -p $(BUILD)
	clang -O2 -Wall -c $< -o $@

$(BUILD)/Portage.icns: Scripts/Icon.swift
	mkdir -p $(BUILD)
	swift -module-cache-path $(BUILD)/Modules $<
	iconutil -c icns $(BUILD)/Portage.iconset -o $@

$(APP)/_CodeSignature/CodeResources: Sources/Portage.swift $(CORE) Sources/Bridge.h $(OBJECTS) $(BUILD)/Portage.icns Resources/Info.plist LICENSE Makefile
	mkdir -p $(APP)/MacOS $(APP)/Resources
	cp Resources/Info.plist $(APP)/
	cp $(BUILD)/Portage.icns LICENSE $(NTFS)/COPYING.LIB $(NTFS)/AUTHORS $(APP)/Resources/
	swiftc $(FLAGS) -module-name Portage Sources/Portage.swift $(CORE) $(OBJECTS) -o $(APP)/MacOS/Portage
	codesign --force --sign - Portage.app
	touch Portage.app

test: $(OBJECTS)
	$(MAKE) -j6 -C $(NTFS)/ntfsprogs mkntfs ntfscat ntfsls ntfsfix
	clang -std=gnu23 -DHAVE_CONFIG_H -I$(NTFS) -I$(NTFS)/include/ntfs-3g -O2 -Wall Tests/Flags.c $(LIB) -o $(BUILD)/Flags
	swiftc $(FLAGS) Tests/Images.swift $(CORE) $(OBJECTS) -o $(BUILD)/Images
	bash Tests/images.sh

device-test: $(OBJECTS)
	swiftc $(FLAGS) -DDEVICE_TEST $(if $(DIRECT),-DDIRECT_IMAGE_TEST) Tests/DeviceTest.swift $(CORE) $(OBJECTS) -o $(BUILD)/DeviceTest
	$(BUILD)/DeviceTest "$(DEVICE)" "$(MOUNT)"
