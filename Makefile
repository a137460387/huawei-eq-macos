# HuaweiEQ HAL plugin (AudioServerPlugIn) build
# 产物: build/HuaweiEQ.driver  —— 可拷到 /Library/Audio/Plug-Ins/HAL/

PLUGIN_NAME := HuaweiEQ
BUNDLE      := build/$(PLUGIN_NAME).driver
SRC         := src/HALPlugin/HuaweiEQ.c
PLIST       := src/HALPlugin/Info.plist
DAEMON_SRC  := src/Daemon/eq_daemon.m
DAEMON_BIN  := build/eq_daemon

CC          := clang
SDK         := $(shell xcrun --show-sdk-path)
CFLAGS      := -Wall -Wextra -O2 -fobjc-arc -mmacosx-version-min=10.13 -isysroot $(SDK)
LDFLAGS     := -bundle -framework CoreFoundation -framework CoreAudio -framework Accelerate

.PHONY: all clean install uninstall reload daemon

all: $(BUNDLE) $(DAEMON_BIN)

$(BUNDLE): $(SRC) $(PLIST)
	@mkdir -p $(BUNDLE)/Contents/MacOS
	@mkdir -p $(BUNDLE)/Contents/Resources
	cp $(PLIST) $(BUNDLE)/Contents/Info.plist
	$(CC) $(CFLAGS) $(LDFLAGS) -o $(BUNDLE)/Contents/MacOS/$(PLUGIN_NAME) $(SRC)
	codesign --force --sign - --timestamp=none $(BUNDLE)
	@echo "built: $(BUNDLE)"

daemon: $(DAEMON_BIN)

$(DAEMON_BIN): $(DAEMON_SRC)
	@mkdir -p build
	$(CC) -Wall -Wextra -O2 -fobjc-arc -mmacosx-version-min=10.13 -isysroot $(SDK) \
		-o $(DAEMON_BIN) $(DAEMON_SRC) \
		-framework Foundation -framework AVFoundation -framework CoreAudio -framework AudioToolbox
	@echo "built: $(DAEMON_BIN)"

clean:
	rm -rf build

# 安装需要 sudo；会重启 coreaudiod（系统声音会短暂中断）
install: all
	sudo rm -rf /Library/Audio/Plug-Ins/HAL/$(PLUGIN_NAME).driver
	sudo cp -R $(BUNDLE) /Library/Audio/Plug-Ins/HAL/
	sudo killall coreaudiod || true
	@echo "installed. 等几秒后在 系统设置→声音→输出 查看 $(PLUGIN_NAME)"

uninstall:
	sudo rm -rf /Library/Audio/Plug-Ins/HAL/$(PLUGIN_NAME).driver
	sudo killall coreaudiod || true

reload:
	sudo killall coreaudiod || true
