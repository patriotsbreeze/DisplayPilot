.PHONY: app debug cli run install icon dmg release clean

app:
	scripts/build-app.sh

debug:
	scripts/build-app.sh --debug

cli:
	swift build -c release --product dpctl

run: app
	open build/DisplayPilot.app

install: app
	ditto build/DisplayPilot.app /Applications/DisplayPilot.app
	mkdir -p $(HOME)/.local/bin && cp build/dpctl $(HOME)/.local/bin/dpctl
	open /Applications/DisplayPilot.app
	@echo "Installed DisplayPilot.app and ~/.local/bin/dpctl (add ~/.local/bin to PATH if needed)."

icon:
	mkdir -p build/AppIcon.iconset
	swift scripts/make-icon.swift build/icon.png build/icon_64.png
	for s in 16 32 128 256 512; do \
	  sips -z $$s $$s build/icon.png --out build/AppIcon.iconset/icon_$${s}x$${s}.png >/dev/null; \
	  sips -z $$((s*2)) $$((s*2)) build/icon.png --out build/AppIcon.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
	sips -z 256 256 build/icon.png --out docs/logo.png >/dev/null

dmg:
	scripts/release.sh --unsigned

release:
	scripts/release.sh --publish

clean:
	rm -rf .build build
