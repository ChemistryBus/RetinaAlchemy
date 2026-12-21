# RetinaAlchemy — 命令行实验工具 + 菜单栏应用
# make          构建全部（CLI 工具 + 菜单栏 App）
# make tools    只构建命令行工具
# make app      只构建菜单栏 App（build/RetinaAlchemy.app，内含后台代理与特权助手）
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
                   app/Sources/RetinaAlchemy/Core/EDIDInjector.swift \
                   app/Sources/RetinaAlchemy/Core/HelperClient.swift \
                   app/Sources/RetinaAlchemy/Core/TierEngine.swift \
                   tools/gen-edid.swift

$(BUILD_DIR)/gen-edid: $(GEN_EDID_SOURCES) $(BRIDGE_HEADER) tools/ra-bridge.m | $(BUILD_DIR)
	swiftc -O -parse-as-library -import-objc-header $(BRIDGE_HEADER) \
		tools/ra-bridge.m $(GEN_EDID_SOURCES) \
		-framework Foundation -framework CoreGraphics -framework IOKit -o $@

# ---- 特权助手（root LaunchDaemon，由 App 经管理员授权脚本安装）----
# 注意：助手与 ra-bridge.m 同为非 ARC 代码（CF 对象手动管理），不能套用 CFLAGS
HELPER_BIN   = $(BUILD_DIR)/RetinaAlchemyHelper
HELPER_PLIST = $(APP_DIR)/Resources/helper-daemon.plist

$(HELPER_BIN): tools/ra-helper.m tools/ra-bridge.m $(BRIDGE_HEADER) | $(BUILD_DIR)
	$(CC) -Wall -Wextra -O2 -framework Foundation -framework IOKit -framework Security \
		-o $@ tools/ra-bridge.m tools/ra-helper.m

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

# ---- 菜单栏 App（swiftc 直接编译 + 手工组装 .app + 临时签名）----
# 不经 SwiftPM：-import-objc-header 注入 IOKit 私有 API 与 ObjC 桥接声明
app: $(APP_BUNDLE)

$(APP_BIN): $(APP_SOURCES) $(BRIDGE_HEADER) tools/ra-bridge.m
	swiftc -O -swift-version 5 -parse-as-library \
		-import-objc-header $(BRIDGE_HEADER) \
		$(APP_SOURCES) tools/ra-bridge.m \
		-framework SwiftUI -framework AppKit -framework IOKit -framework CoreGraphics -o $@

$(APP_BUNDLE): $(APP_BIN) $(BUILD_DIR)/gen-edid $(HELPER_BIN) $(APP_DIR)/Resources/Info.plist $(APP_DIR)/Resources/AppIcon.icns $(HELPER_PLIST)
	rm -rf $(APP_BUNDLE)
	mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	cp $(APP_BIN) $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
	cp $(BUILD_DIR)/gen-edid $(APP_BUNDLE)/Contents/MacOS/RetinaAlchemyAgent
	cp $(HELPER_BIN) $(APP_BUNDLE)/Contents/MacOS/RetinaAlchemyHelper
	cp $(HELPER_PLIST) $(APP_BUNDLE)/Contents/Resources/helper-daemon.plist
	cp $(APP_DIR)/Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	cp $(APP_DIR)/Resources/AppIcon.icns $(APP_BUNDLE)/Contents/Resources/AppIcon.icns
	# 先给两个内嵌程序正式签名（链接器留下的临时签名不够规范），再封整个包。
	# --timestamp=none：自签名的指纹不随签署时间变化，同样的代码重编后指纹不变，
	# 系统助手的调用白名单才不会因为一次无关的重新编译就过期（过期=要重输密码重装）
	codesign --force --timestamp=none --sign - $(APP_BUNDLE)/Contents/MacOS/RetinaAlchemyHelper
	codesign --force --timestamp=none --sign - $(APP_BUNDLE)/Contents/MacOS/RetinaAlchemyAgent
	codesign --force --timestamp=none --sign - $(APP_BUNDLE)
	@echo "✅ 已生成 $(APP_BUNDLE)（双击即可使用）"

clean:
	rm -rf $(BUILD_DIR)

.PHONY: all tools app clean
