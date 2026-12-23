.PHONY: app install test strings uitest clean

app: ## build/Magic.app
	scripts/build.sh

install: ## Build and install, see ./install.sh --help
	./install.sh

test: strings ## Tests of the core, and the translation
	scripts/build.sh check
	build/CoreTests

strings: ## Every string is translated and used
	scripts/build.sh strings
	scripts/check-strings.py

uitest: ## Operate the real window in both languages, on a made-up repository
	scripts/build.sh uitest
	scripts/uitest.sh en
	scripts/uitest.sh zh-Hant

clean:
	rm -rf build
