APP         := DevPorts.app
BIN         := .build/release/DevPorts
INSTALL_DIR := $(HOME)/Applications

.PHONY: build app install uninstall run list test clean

build:
	swift build -c release

app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BIN) $(APP)/Contents/MacOS/DevPorts
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)

install: app
	-pkill -x DevPorts
	@while pgrep -x DevPorts >/dev/null; do sleep 0.1; done
	mkdir -p $(INSTALL_DIR)
	rm -rf $(INSTALL_DIR)/$(APP)
	cp -R $(APP) $(INSTALL_DIR)/
	open $(INSTALL_DIR)/$(APP)
	@echo "Installed to $(INSTALL_DIR)/$(APP)"

uninstall:
	-pkill -x DevPorts
	rm -rf $(INSTALL_DIR)/$(APP)

run: app
	-pkill -x DevPorts
	@while pgrep -x DevPorts >/dev/null; do sleep 0.1; done
	open $(APP)

# Print what the app sees, without the UI (useful for tuning the filter).
list: build
	$(BIN) --list

test:
	swift test

clean:
	rm -rf .build $(APP)
