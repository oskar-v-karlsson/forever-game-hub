PYTHON ?= python3

.PHONY: check zip clean

# Offline checks: TOC sanity, release-version logic and the Lua 5.1 test suite (needs: pip install lupa).
check:
	$(PYTHON) tools/check.py

# dist/ForeverGameHub-v<version>.zip (unzip into the AddOns folder). RELEASE=X.Y.Z (the release workflow) names the
# zip after that version and writes it into the zipped .toc.
RELEASE ?=
zip:
	$(PYTHON) tools/check.py zip $(RELEASE)

clean:
	rm -rf dist tools/__pycache__
