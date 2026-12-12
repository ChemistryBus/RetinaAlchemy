# RetinaAlchemy — 命令行实验工具 + 菜单栏应用
# make          构建全部（CLI 工具 + 菜单栏 App）
# make tools    只构建命令行工具
# make app      只构建菜单栏 App（build/RetinaAlchemy.app）
# make clean    清除全部编译产物

CC      = clang
CFLAGS  = -Wall -Wextra -O2 -fobjc-arc
FRAMEWORKS = -framework Foundation -framework CoreGraphics -framework IOKit

BUILD_DIR = build
TOOLS = force-edid dump-edid list-modes set-mode switch-twice switch-hold

# ---- App ----
APP_NAME    = RetinaAlchemy
APP_DIR     = app
APP_BUNDLE  = $(BUILD_DIR)/$(APP_NAME).app
APP_BIN     = $(BUILD_DIR)/$(APP_NAME)
BRIDGE_HEADER = $(APP_DIR)/Sources/CAVService/include/CAVService.h
APP_SOURCES = $(shell find $(APP_DIR)/Sources/RetinaAlchemy -name '*.swift' 2>/dev/null)

all: tools app

# ---- 命令行工具 ----
tools: $(TOOLS:%=$(BUILD_DIR)/%) $(BUILD_DIR)/gen-edid

$(BUILD_DIR)/%: tools/%.m | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(FRAMEWORKS) -o $@ $<

# gen-edid：Swift 编写，复用 app 的 EDID 核心 + 设置 + ObjC 桥接层
GEN_EDID_SOURCES = app/Sources/RetinaAlchemy/Core/EDID.swift \
                   app/Sources/RetinaAlchemy/Core/EDIDGenerator.swift \
                   app/Sources/RetinaAlchemy/Core/AppSettings.swift \
                   app/Sources/RetinaAlchemy/Core/Localization.swift \
                   app/Sources/RetinaAlchemy/Core/DisplayManager.swift \
                   tools/gen-edid.swift

$(BUILD_DIR)/gen-edid: $(GEN_EDID_SOURCES) $(BRIDGE_HEADER) tools/ra-bridge.m | $(BUILD_DIR)
	swiftc -O -parse-as-library -import-objc-header $(BRIDGE_HEADER) \
		tools/ra-bridge.m $(GEN_EDID_SOURCES) \
		-framework Foundation -framework CoreGraphics -framework IOKit -o $@

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

# ---- 菜单栏 App（swiftc 直接编译 + 手工组装 .app + 临时签名）----
# 不经 SwiftPM：-import-objc-header 注入 IOKit 私有 API 与 ObjC 桥接声明
app: $(APP_BUNDLE)

$(APP_BIN): $(APP_SOURCES) $(BRIDGE_HEADER) tools/ra-bridge.m
	swiftc -O -swift-version 5 -parse-as-library \
		-import-objc-header $(BRIDGE_HEADER) \
		$(APP_SOURCES) tools/ra-bridge.m \
		-framework SwiftUI -framework AppKit -framework IOKit -framework CoreGraphics \
		-o $@

$(APP_BUNDLE): $(APP_BIN) $(BUILD_DIR)/gen-edid $(APP_DIR)/Resources/Info.plist $(APP_DIR)/Resources/AppIcon.icns
	rm -rf $(APP_BUNDLE)
	mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	cp $(APP_BIN) $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
	cp $(BUILD_DIR)/gen-edid $(APP_BUNDLE)/Contents/MacOS/RetinaAlchemyAgent
	cp $(APP_DIR)/Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	cp $(APP_DIR)/Resources/AppIcon.icns $(APP_BUNDLE)/Contents/Resources/AppIcon.icns
	codesign --force --sign - $(APP_BUNDLE)
	@echo "✅ 已生成 $(APP_BUNDLE)（双击即可使用）"

clean:
	rm -rf $(BUILD_DIR)

.PHONY: all tools app clean
